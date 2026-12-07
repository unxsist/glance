import Foundation
import GlanceCore

/// Something an agent pushes to a board without drawing pixels itself. One
/// flat struct for every kind keeps the JSON API forgiving: fields that do
/// not apply to a kind are ignored.
public struct Card {
    public enum Kind: String, CaseIterable, Sendable {
        case notification, progress, question, metric, image
    }

    public var id: String
    public var kind: Kind
    public var title: String
    /// Notification text, or a caption under an image.
    public var body: String?
    public var tone: HUD.Tone
    /// Name of an image in the app's assets (`img/<name>.qoi`). Unknown names
    /// fall back to a small letter badge so nothing breaks.
    public var icon: String?
    /// Who sent it, e.g. "claude" or "opencode · api". Shown on the card edge.
    public var source: String?

    /// Progress 0...1, or nil for indeterminate.
    public var value: Double?
    /// Line under the progress bar, e.g. "step 3 of 7".
    public var detail: String?

    /// Question choices, 1 to 4.
    public var options: [String]
    /// When an unanswered question gives up.
    public var expires: Date?

    /// Metric samples, oldest first.
    public var values: [Double]
    public var unit: String?
    /// "line" (default) or "bars".
    public var chart: String?

    public var image: Bitmap?

    public var created: Date
    public var updated: Date

    public init(
        id: String, kind: Kind, title: String, body: String? = nil, tone: HUD.Tone = .accent,
        icon: String? = nil, source: String? = nil, value: Double? = nil, detail: String? = nil,
        options: [String] = [], expires: Date? = nil, values: [Double] = [], unit: String? = nil,
        chart: String? = nil, image: Bitmap? = nil, created: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.body = body
        self.tone = tone
        self.icon = icon
        self.source = source
        self.value = value
        self.detail = detail
        self.options = options
        self.expires = expires
        self.values = values
        self.unit = unit
        self.chart = chart
        self.image = image
        self.created = created
        self.updated = created
    }

    /// Caps that keep a card drawable on a 320x240 panel and bound memory.
    public enum Limits {
        public static let title = 120
        public static let body = 600
        public static let option = 40
        public static let options = 4
        public static let values = 240
        public static let cardsPerBoard = 32
    }

    /// The card as JSON (images are summarised, not embedded).
    public var json: JSONValue {
        .object([
            ("id", .string(id)),
            ("kind", .string(kind.rawValue)),
            ("title", .string(title)),
            ("body", body.map { .string($0) }),
            ("tone", .string(Card.toneName(tone))),
            ("icon", icon.map { .string($0) }),
            ("source", source.map { .string($0) }),
            ("value", kind == .progress ? Optional(JSONValue(value)) : nil),
            ("detail", detail.map { .string($0) }),
            ("options", options.isEmpty ? nil : .array(options.map { .string($0) })),
            ("expires", expires.map { .string(ISO8601DateFormatter().string(from: $0)) }),
            ("values", values.isEmpty ? nil : .array(values.map { .number($0) })),
            ("unit", unit.map { .string($0) }),
            ("chart", chart.map { .string($0) }),
            ("image", image.map { .object(["width": .number(Double($0.width)), "height": .number(Double($0.height))]) }),
            ("created", .string(ISO8601DateFormatter().string(from: created))),
            ("updated", .string(ISO8601DateFormatter().string(from: updated))),
        ])
    }

    // MARK: Parsing

    /// Tone names agents may use. Synonyms are accepted because agents guess.
    public static func tone(named name: String) -> HUD.Tone? {
        switch name.lowercased() {
        case "accent", "info", "primary", "cyan", "default": return .accent
        case "accent2", "secondary", "magenta", "pink": return .accent2
        case "ok", "success", "done", "green", "good": return .ok
        case "warn", "warning", "attention", "yellow", "caution": return .warn
        case "danger", "error", "fail", "failure", "red", "critical": return .danger
        case "dim", "muted", "neutral", "grey", "gray": return .dim
        default: return nil
        }
    }

    public static func toneName(_ tone: HUD.Tone) -> String {
        switch tone {
        case .accent: return "accent"
        case .accent2: return "accent2"
        case .ok: return "ok"
        case .warn: return "warn"
        case .danger: return "danger"
        case .dim: return "dim"
        }
    }

    static func clip(_ s: String, _ n: Int) -> String {
        s.count <= n ? s : String(s.prefix(n - 1)) + "…"
    }

    /// Applies the fields present in `json` to this card (used for both
    /// create and update). Problems are appended to `issues`; the card keeps
    /// its previous value for any field that was wrong.
    mutating func apply(_ json: JSONValue, issues: inout [String]) {
        if let v = json["title"] {
            if let s = v.string { title = Card.clip(s, Limits.title) } else { issues.append("title must be a string") }
        }
        if let v = json["body"] ?? json["message"] ?? json["text"] {
            if let s = v.string { body = Card.clip(s, Limits.body) } else if v.isNull { body = nil } else { issues.append("body must be a string") }
        }
        if let v = json["tone"] {
            if let s = v.string, let t = Card.tone(named: s) { tone = t } else {
                issues.append("tone must be one of accent, accent2, ok, warn, danger, dim")
            }
        }
        if let v = json["icon"] { icon = v.string.map { Card.clip($0, 40) } }
        if let v = json["source"] { source = v.string.map { Card.clip($0, 40) } }
        if let v = json["detail"] { detail = v.string.map { Card.clip($0, Limits.body) } }
        if let v = json["value"] {
            if v.isNull { value = nil } else if let d = v.double {
                // Accept percentages too: 42 means 42 %.
                value = max(0, min(1, d > 1 ? d / 100 : d))
            } else { issues.append("value must be a number 0...1 or null") }
        }
        if let v = json["indeterminate"], v.bool == true { value = nil }
        if let v = json["options"] {
            if let a = v.array {
                let labels = a.compactMap { $0.string?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                if labels.count != a.count { issues.append("options must be non-empty strings") }
                if labels.count > Limits.options { issues.append("at most \(Limits.options) options; extra ones dropped") }
                options = labels.prefix(Limits.options).map { Card.clip($0, Limits.option) }
            } else { issues.append("options must be an array of strings") }
        }
        if let v = json["values"] {
            if let a = v.array {
                let numbers = a.compactMap(\.double)
                if numbers.count != a.count { issues.append("values must be numbers") }
                values = Array(numbers.suffix(Limits.values))
            } else if let d = v.double {
                values = [d]
            } else { issues.append("values must be an array of numbers") }
        }
        if let v = json["append"] {
            // Metric streaming: add samples to the end.
            let more = v.array?.compactMap(\.double) ?? v.double.map { [$0] } ?? []
            values = Array((values + more).suffix(Limits.values))
        }
        if let v = json["unit"] { unit = v.string.map { Card.clip($0, 12) } }
        if let v = json["chart"] {
            if let s = v.string?.lowercased(), ["line", "bars"].contains(s) { chart = s } else { issues.append("chart must be line or bars") }
        }
    }
}

/// The cards on one board, newest first, plus which one is being looked at.
/// Not thread-safe: mutate it only where the board's deck is mutated.
public final class AgentFeed {
    public private(set) var cards: [Card] = []
    /// Index into `cards` of the card shown large.
    public var selected = 0

    /// Called when the user taps an option (index) or dismisses a question (nil).
    public var onAnswer: ((_ cardID: String, _ option: Int?) -> Void)?
    /// Called when the user dismisses any card.
    public var onDismiss: ((_ cardID: String) -> Void)?

    public init(cards: [Card] = []) {
        self.cards = cards
    }

    public func card(_ id: String) -> Card? { cards.first { $0.id == id } }

    /// Adds a card on top, or replaces the one with the same id in place.
    public func upsert(_ card: Card) {
        if let i = cards.firstIndex(where: { $0.id == card.id }) {
            cards[i] = card
            return
        }
        cards.insert(card, at: 0)
        selected = 0
        // Drop the oldest cards that are not questions; questions only leave
        // when answered or expired, so an agent never waits on a lost card.
        while cards.count > Card.Limits.cardsPerBoard, let old = cards.lastIndex(where: { $0.kind != .question }) {
            cards.remove(at: old)
        }
    }

    @discardableResult
    public func remove(_ id: String) -> Card? {
        guard let i = cards.firstIndex(where: { $0.id == id }) else { return nil }
        let card = cards.remove(at: i)
        if selected >= cards.count { selected = max(0, cards.count - 1) } else if i < selected { selected -= 1 }
        return card
    }

    public func removeAll() {
        cards.removeAll()
        selected = 0
    }

    public var current: Card? { cards.indices.contains(selected) ? cards[selected] : nil }
}
