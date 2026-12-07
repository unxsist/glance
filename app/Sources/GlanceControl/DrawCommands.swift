import Foundation
import GlanceCore

/// One problem found in a drawing, reported back to the agent that sent it.
public struct DrawIssue: Equatable, CustomStringConvertible, Sendable {
    /// Index of the command in the list, or nil for problems with the list itself.
    public var index: Int?
    public var op: String?
    public var message: String

    public init(index: Int?, op: String?, message: String) {
        self.index = index
        self.op = op
        self.message = message
    }

    public var description: String {
        switch (index, op) {
        case let (i?, op?): return "#\(i) \(op): \(message)"
        case let (i?, nil): return "#\(i): \(message)"
        default: return message
        }
    }

    public var json: JSONValue {
        .object([("index", index.map { JSONValue($0) }), ("op", op.map { .string($0) }), ("message", .string(message))])
    }
}

/// A colour in a drawing: a hex literal or a theme role, with optional alpha.
/// Roles follow the board's theme, so a drawing re-skins with the rest of the deck.
public enum ColorSpec: Equatable, Sendable {
    case rgba(Color)
    case role(String, alpha: Double)

    public static let roles = ["background", "panel", "edge", "text", "dim", "accent", "accent2", "ok", "warn", "danger", "white", "black", "clear"]

    /// Parses `#RGB`, `#RRGGBB`, `#RRGGBBAA`, or a role name like `accent`,
    /// optionally with an alpha suffix: `accent@0.4`.
    public static func parse(_ text: String) -> ColorSpec? {
        var s = text.trimmingCharacters(in: .whitespaces).lowercased()
        var alpha = 1.0
        if let at = s.firstIndex(of: "@") {
            guard let a = Double(s[s.index(after: at)...]), a.isFinite else { return nil }
            alpha = max(0, min(1, a))
            s = String(s[..<at])
        }
        if s.hasPrefix("#") {
            let hex = s.dropFirst()
            guard hex.allSatisfy(\.isHexDigit), let v = UInt32(hex, radix: 16) else { return nil }
            var color: Color
            switch hex.count {
            case 3:
                let r = (v >> 8) & 0xF, g = (v >> 4) & 0xF, b = v & 0xF
                color = Color(r: UInt8(r * 17), g: UInt8(g * 17), b: UInt8(b * 17))
            case 6: color = Color(v)
            case 8: color = Color(packed: v)
            default: return nil
            }
            return .rgba(color.faded(alpha))
        }
        let role: String
        switch s {
        case "textdim", "text-dim", "text_dim", "dim", "muted": role = "dim"
        case "bg", "background": role = "background"
        case "transparent", "none", "clear": role = "clear"
        case "border", "line", "grid", "edge": role = "edge"
        default:
            if roles.contains(s) {
                role = s
            } else if let tone = Card.tone(named: s) {
                role = Card.toneName(tone)
            } else {
                return nil
            }
        }
        return .role(role, alpha: alpha)
    }

    public func resolve(_ theme: Theme) -> Color {
        switch self {
        case .rgba(let c): return c
        case .role(let name, let alpha):
            let base: Color
            switch name {
            case "background": base = theme.background
            case "panel": base = theme.panel
            case "edge": base = theme.edge
            case "text": base = theme.text
            case "dim": base = theme.textDim
            case "accent2": base = theme.accent2
            case "ok": base = theme.ok
            case "warn": base = theme.warn
            case "danger": base = theme.danger
            case "white": base = .white
            case "black": base = .black
            case "clear": base = .clear
            default: base = theme.accent
            }
            return base.faded(alpha)
        }
    }

    public var text: String {
        switch self {
        case .rgba(let c): return String(format: "#%02x%02x%02x%02x", c.r, c.g, c.b, c.a)
        case .role(let name, let alpha): return alpha >= 1 ? name : "\(name)@\(alpha)"
        }
    }
}

/// Font roles a drawing may name; they map onto `Fonts`.
public enum FontRole: String, CaseIterable, Sendable {
    case tiny, small, body, large, mono, label, labelSmall, labelBold, heading, title, titleLarge, display, displayLarge, numeral, numeralHuge

    public static func parse(_ text: String) -> FontRole? {
        let key = text.lowercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "")
        return allCases.first { $0.rawValue.lowercased() == key }
    }

    public func font(_ fonts: Fonts) -> Font {
        switch self {
        case .tiny: return fonts.tiny
        case .small: return fonts.small
        case .body: return fonts.body
        case .large: return fonts.large
        case .mono: return fonts.mono
        case .label: return fonts.label
        case .labelSmall: return fonts.labelSmall
        case .labelBold: return fonts.labelBold
        case .heading: return fonts.heading
        case .title: return fonts.title
        case .titleLarge: return fonts.titleLarge
        case .display: return fonts.display
        case .displayLarge: return fonts.displayLarge
        case .numeral: return fonts.numeral
        case .numeralHuge: return fonts.numeralHuge
        }
    }
}

/// One drawing instruction. Agents send these as JSON objects with an `op`
/// field; see `docs/agent-api.md` for the schema. Every value is already
/// validated and clamped, so executing a command cannot trap or run away.
public enum DrawCommand: Equatable {
    case clear(ColorSpec)
    /// The standard HUD backdrop (dark fill and faint grid).
    case background
    case header(title: String, trailing: String?)
    case rect(Rect, color: ColorSpec, fill: Bool, width: Int, radius: Int, chamfer: Int)
    case gradient(Rect, from: ColorSpec, to: ColorSpec, horizontal: Bool)
    case line(Point, Point, color: ColorSpec, width: Double)
    case polyline([Point], color: ColorSpec, width: Double, closed: Bool)
    case polygon([Point], color: ColorSpec, fill: Bool, width: Double)
    case circle(Point, radius: Int, color: ColorSpec, fill: Bool, width: Double)
    case ring(Point, radius: Int, thickness: Double, start: Double, end: Double, color: ColorSpec)
    case text(String, at: Point, font: FontRole, color: ColorSpec, align: TextAlign, maxWidth: Int?)
    case paragraph(String, in: Rect, font: FontRole, color: ColorSpec, align: TextAlign, lineSpacing: Int, maxLines: Int?)
    case panel(Rect, title: String?, tone: HUD.Tone, highlighted: Bool)
    case button(Rect, label: String, tone: HUD.Tone)
    case bar(Rect, value: Double, tone: HUD.Tone, segments: Int)
    case sparkline(Rect, values: [Double], tone: HUD.Tone, max: Double?)
    case gauge(Point, radius: Int, value: Double, tone: HUD.Tone, thickness: Double, label: String?)
    case badge(Point, text: String, tone: HUD.Tone)
    case dot(Point, tone: HUD.Tone, pulsing: Bool)
    case stat(Point, label: String, value: String, tone: HUD.Tone)
    case image(Bitmap, in: Rect, fit: ImageFit)
    case pixels(Point, scale: Int, rows: [String], palette: [Character: ColorSpec])
    case scanlines(Rect?, opacity: Double)

    public enum ImageFit: String, Sendable {
        /// Scale to fit inside the rect, keeping the aspect ratio (default).
        case contain
        /// Scale to fill the rect, keeping the aspect ratio and cropping.
        case cover
        /// Scale to exactly the rect.
        case stretch
        /// Draw at natural size from the rect's top left.
        case none
    }

    public static func == (a: DrawCommand, b: DrawCommand) -> Bool {
        // Bitmaps compare by identity; good enough for tests and dedupe.
        a.json == b.json
    }

    public var op: String {
        switch self {
        case .clear: return "clear"
        case .background: return "background"
        case .header: return "header"
        case .rect: return "rect"
        case .gradient: return "gradient"
        case .line: return "line"
        case .polyline: return "polyline"
        case .polygon: return "polygon"
        case .circle: return "circle"
        case .ring: return "ring"
        case .text: return "text"
        case .paragraph: return "paragraph"
        case .panel: return "panel"
        case .button: return "button"
        case .bar: return "bar"
        case .sparkline: return "sparkline"
        case .gauge: return "gauge"
        case .badge: return "badge"
        case .dot: return "dot"
        case .stat: return "stat"
        case .image: return "image"
        case .pixels: return "pixels"
        case .scanlines: return "scanlines"
        }
    }
}

// MARK: - Limits

/// Hard caps on a drawing. They keep one request from stalling the render
/// loop: the most expensive valid drawing still renders in well under a second.
public enum DrawLimits {
    public static let commands = 1000
    public static let points = 512
    public static let textLength = 500
    public static let paragraphLength = 2000
    public static let values = 512
    public static let coordinate = 2000
    public static let radius = 400
    public static let strokeWidth = 32.0
    public static let images = 8
    public static let pixelRows = 240
    public static let pixelColumns = 320
    /// Approximate pixel operations per drawing (see `DrawCommand.cost`).
    public static let budget = 40_000_000
}

// MARK: - Parsing

/// A parsed, validated drawing plus what was wrong with the input.
public struct DrawProgram {
    public var commands: [DrawCommand]
    public var issues: [DrawIssue]

    public init(commands: [DrawCommand], issues: [DrawIssue] = []) {
        self.commands = commands
        self.issues = issues
    }

    /// Parses `{"commands": [...]}` or a bare array of commands. Bad commands
    /// are skipped and reported; good ones are kept.
    public static func parse(_ json: JSONValue) -> DrawProgram {
        let list: [JSONValue]
        if let a = json.array {
            list = a
        } else if let a = json["commands"]?.array {
            list = a
        } else {
            return DrawProgram(commands: [], issues: [DrawIssue(index: nil, op: nil, message: "expected an array of commands, or an object with a \"commands\" array")])
        }
        var program = DrawProgram(commands: [])
        if list.count > DrawLimits.commands {
            program.issues.append(DrawIssue(index: nil, op: nil, message: "\(list.count) commands; only the first \(DrawLimits.commands) are used"))
        }
        var images = 0
        for (i, item) in list.prefix(DrawLimits.commands).enumerated() {
            var issues: [String] = []
            let op = item["op"]?.string
            if let command = DrawCommand.parse(item, issues: &issues) {
                if case .image = command {
                    images += 1
                    if images > DrawLimits.images {
                        program.issues.append(DrawIssue(index: i, op: op, message: "at most \(DrawLimits.images) images per drawing; skipped"))
                        continue
                    }
                }
                program.commands.append(command)
            }
            program.issues += issues.map { DrawIssue(index: i, op: op, message: $0) }
        }
        return program
    }

    public var json: JSONValue { .array(commands.map(\.json)) }
}

/// Reads one command's fields, tracking which keys were used so unknown keys
/// (usually typos) can be reported.
struct FieldReader {
    let object: [String: JSONValue]
    var used: Set<String> = ["op"]
    var issues: [String] = []

    init(_ object: [String: JSONValue]) { self.object = object }

    mutating func value(_ keys: String...) -> (String, JSONValue)? {
        for key in keys {
            if let v = object[key], !v.isNull {
                used.insert(key)
                return (key, v)
            }
            if object[key] != nil { used.insert(key) }
        }
        return nil
    }

    mutating func number(_ keys: String..., default def: Double? = nil, range: ClosedRange<Double>? = nil, required: Bool = false) -> Double? {
        var found: (String, JSONValue)?
        for key in keys where found == nil {
            if let v = object[key], !v.isNull { used.insert(key); found = (key, v) }
        }
        guard let (key, v) = found else {
            if required { issues.append("missing \(keys[0])") }
            return def
        }
        guard let d = v.double else {
            issues.append("\(key) must be a number")
            return required ? nil : def
        }
        if let range, !range.contains(d) {
            let clamped = Swift.max(range.lowerBound, Swift.min(range.upperBound, d))
            issues.append("\(key) \(DrawProgram.fmt(d)) out of range \(DrawProgram.fmt(range.lowerBound))...\(DrawProgram.fmt(range.upperBound)); clamped")
            return clamped
        }
        return d
    }

    mutating func int(_ keys: String..., default def: Int? = nil, range: ClosedRange<Int>, required: Bool = false) -> Int? {
        var found: (String, JSONValue)?
        for key in keys where found == nil {
            if let v = object[key], !v.isNull { used.insert(key); found = (key, v) }
        }
        guard let (key, v) = found else {
            if required { issues.append("missing \(keys[0])") }
            return def
        }
        guard let d = v.double else {
            issues.append("\(key) must be a number")
            return required ? nil : def
        }
        let n = Int(Swift.max(-1e9, Swift.min(1e9, d)).rounded())
        if !range.contains(n) {
            issues.append("\(key) \(n) out of range \(range.lowerBound)...\(range.upperBound); clamped")
            return Swift.max(range.lowerBound, Swift.min(range.upperBound, n))
        }
        return n
    }

    mutating func string(_ keys: String..., required: Bool = false, limit: Int = DrawLimits.textLength) -> String? {
        var found: (String, JSONValue)?
        for key in keys where found == nil {
            if let v = object[key], !v.isNull { used.insert(key); found = (key, v) }
        }
        guard let (key, v) = found else {
            if required { issues.append("missing \(keys[0])") }
            return nil
        }
        let s: String
        switch v {
        case .string(let t): s = t
        case .number(let n): s = DrawProgram.fmt(n)
        case .bool(let b): s = b ? "true" : "false"
        default:
            issues.append("\(key) must be a string")
            return nil
        }
        if s.count > limit {
            issues.append("\(key) longer than \(limit) characters; cut")
            return String(s.prefix(limit))
        }
        return s
    }

    mutating func bool(_ key: String, default def: Bool) -> Bool {
        guard let v = object[key] else { return def }
        used.insert(key)
        guard let b = v.bool else {
            issues.append("\(key) must be true or false")
            return def
        }
        return b
    }

    mutating func color(_ keys: String..., default def: ColorSpec) -> ColorSpec {
        for key in keys {
            guard let v = object[key] else { continue }
            used.insert(key)
            if let s = v.string, let c = ColorSpec.parse(s) { return c }
            issues.append("\(key) \(v.serialized()) is not a colour; use #rrggbb, #rrggbbaa or a role (\(ColorSpec.roles.joined(separator: ", "))), optionally with @alpha")
            return def
        }
        return def
    }

    mutating func tone(default def: HUD.Tone = .accent) -> HUD.Tone {
        guard let v = object["tone"] ?? object["color"] else { return def }
        used.insert(object["tone"] != nil ? "tone" : "color")
        if let s = v.string, let t = Card.tone(named: s) { return t }
        issues.append("tone \(v.serialized()) unknown; use accent, accent2, ok, warn, danger or dim")
        return def
    }

    mutating func font(default def: FontRole) -> FontRole {
        guard let v = object["font"] else { return def }
        used.insert("font")
        if let s = v.string, let f = FontRole.parse(s) { return f }
        issues.append("font \(v.serialized()) unknown; use one of \(FontRole.allCases.map(\.rawValue).joined(separator: ", "))")
        return def
    }

    mutating func align() -> TextAlign {
        guard let v = object["align"] else { return .left }
        used.insert("align")
        switch v.string?.lowercased() {
        case "left", "start": return .left
        case "center", "centre", "middle": return .center
        case "right", "end": return .right
        default:
            issues.append("align must be left, center or right")
            return .left
        }
    }

    static let c = Double(DrawLimits.coordinate)

    /// A point from `x`/`y`, or from an `[x, y]` array under `key`.
    mutating func point(_ key: String? = nil, x xKey: String = "x", y yKey: String = "y", required: Bool = true) -> Point? {
        if let key, let v = object[key] {
            used.insert(key)
            guard let p = FieldReader.point(v) else {
                issues.append("\(key) must be [x, y]")
                return nil
            }
            return p
        }
        let r = -FieldReader.c...FieldReader.c
        guard let x = number(xKey, range: r, required: required), let y = number(yKey, range: r, required: required) else { return nil }
        return Point(Int(x.rounded()), Int(y.rounded()))
    }

    static func point(_ v: JSONValue) -> Point? {
        if let a = v.array, a.count == 2, let x = a[0].double, let y = a[1].double {
            return Point(Int(Swift.max(-c, Swift.min(c, x)).rounded()), Int(Swift.max(-c, Swift.min(c, y)).rounded()))
        }
        if let x = v["x"]?.double, let y = v["y"]?.double {
            return Point(Int(Swift.max(-c, Swift.min(c, x)).rounded()), Int(Swift.max(-c, Swift.min(c, y)).rounded()))
        }
        return nil
    }

    /// A rect from `x`/`y`/`w`/`h` (or `width`/`height`), or `rect: [x, y, w, h]`.
    mutating func rect(required: Bool = true, default def: Rect? = nil) -> Rect? {
        if let v = object["rect"] {
            used.insert("rect")
            if let a = v.array, a.count == 4, case let n = a.compactMap(\.double), n.count == 4 {
                let k = n.map { Int(Swift.max(-FieldReader.c, Swift.min(FieldReader.c, $0)).rounded()) }
                return Rect(k[0], k[1], Swift.max(0, k[2]), Swift.max(0, k[3]))
            }
            issues.append("rect must be [x, y, w, h]")
            return nil
        }
        let hasAny = ["x", "y", "w", "h", "width", "height"].contains { object[$0] != nil }
        if !hasAny, let def { return def }
        let r = -FieldReader.c...FieldReader.c
        let size = 0...FieldReader.c
        guard let x = number("x", range: r, required: required),
              let y = number("y", range: r, required: required),
              let w = number("w", "width", range: size, required: required),
              let h = number("h", "height", range: size, required: required) else { return nil }
        return Rect(Int(x.rounded()), Int(y.rounded()), Int(w.rounded()), Int(h.rounded()))
    }

    /// Points from `[[x, y], ...]`, `[{x, y}, ...]` or a flat `[x0, y0, x1, y1, ...]`.
    mutating func points(_ key: String = "points", minimum: Int) -> [Point]? {
        guard let v = object[key] else {
            issues.append("missing \(key)")
            return nil
        }
        used.insert(key)
        guard let a = v.array else {
            issues.append("\(key) must be an array of [x, y] pairs")
            return nil
        }
        var out: [Point] = []
        if a.allSatisfy({ $0.double != nil }) {
            guard a.count % 2 == 0 else {
                issues.append("\(key) as a flat list needs an even number of values")
                return nil
            }
            out = stride(from: 0, to: a.count, by: 2).map {
                Point(Int(Swift.max(-FieldReader.c, Swift.min(FieldReader.c, a[$0].double!)).rounded()),
                      Int(Swift.max(-FieldReader.c, Swift.min(FieldReader.c, a[$0 + 1].double!)).rounded()))
            }
        } else {
            for item in a {
                guard let p = FieldReader.point(item) else {
                    issues.append("\(key) must be an array of [x, y] pairs")
                    return nil
                }
                out.append(p)
            }
        }
        if out.count > DrawLimits.points {
            issues.append("\(out.count) points; only the first \(DrawLimits.points) are used")
            out = Array(out.prefix(DrawLimits.points))
        }
        guard out.count >= minimum else {
            issues.append("needs at least \(minimum) points")
            return nil
        }
        return out
    }

    mutating func values(_ key: String = "values") -> [Double]? {
        guard let v = object[key] else {
            issues.append("missing \(key)")
            return nil
        }
        used.insert(key)
        guard let a = v.array else {
            issues.append("\(key) must be an array of numbers")
            return nil
        }
        let numbers = a.compactMap(\.double)
        if numbers.count != a.count { issues.append("\(key): \(a.count - numbers.count) non-numbers ignored") }
        if numbers.count > DrawLimits.values { issues.append("\(key): only the last \(DrawLimits.values) are used") }
        return Array(numbers.suffix(DrawLimits.values))
    }

    mutating func reportUnknownKeys() {
        let unknown = Set(object.keys).subtracting(used).sorted()
        if !unknown.isEmpty { issues.append("ignored unknown field\(unknown.count == 1 ? "" : "s") \(unknown.joined(separator: ", "))") }
    }
}

extension DrawProgram {
    static func fmt(_ d: Double) -> String {
        d == d.rounded() && abs(d) < 1e15 ? String(Int64(d)) : String(d)
    }
}

extension DrawCommand {
    /// Parses one command. Returns nil (with a reason in `issues`) when the
    /// command cannot be drawn; returns the command with notes in `issues`
    /// when it was usable but something was clamped or ignored.
    public static func parse(_ json: JSONValue, issues: inout [String]) -> DrawCommand? {
        guard let object = json.object else {
            issues.append("each command must be a JSON object")
            return nil
        }
        guard let op = object["op"]?.string?.lowercased() else {
            issues.append("missing op")
            return nil
        }
        var f = FieldReader(object)
        let width = { (f: inout FieldReader) -> Double in f.number("width", "lineWidth", "stroke", default: 1, range: 0.5...DrawLimits.strokeWidth)! }
        let command: DrawCommand?
        switch op {
        case "clear", "fill":
            command = .clear(f.color("color", default: .role("background", alpha: 1)))
        case "background", "hud":
            command = .background
        case "header", "title":
            command = f.string("title", "text", required: true, limit: 80).map { .header(title: $0, trailing: f.string("trailing", limit: 40)) }
        case "rect", "rectangle", "box":
            if let r = f.rect() {
                let fill = f.bool("fill", default: true)
                command = .rect(r, color: f.color("color", default: .role("accent", alpha: 1)), fill: fill,
                                width: Int(width(&f).rounded()), radius: f.int("radius", default: 0, range: 0...200)!,
                                chamfer: f.int("chamfer", "cut", default: 0, range: 0...200)!)
            } else { command = nil }
        case "gradient":
            if let r = f.rect() {
                command = .gradient(r, from: f.color("from", default: .role("accent", alpha: 0.3)), to: f.color("to", default: .role("clear", alpha: 1)),
                                    horizontal: f.bool("horizontal", default: false))
            } else { command = nil }
        case "line":
            let a = f.object["from"] != nil ? f.point("from") : f.point(x: "x1", y: "y1")
            let b = f.object["to"] != nil ? f.point("to") : f.point(x: "x2", y: "y2")
            if let a, let b {
                command = .line(a, b, color: f.color("color", default: .role("accent", alpha: 1)), width: width(&f))
            } else { command = nil }
        case "polyline", "path":
            command = f.points(minimum: 2).map {
                .polyline($0, color: f.color("color", default: .role("accent", alpha: 1)), width: width(&f), closed: f.bool("closed", default: false))
            }
        case "polygon":
            command = f.points(minimum: 3).map {
                .polygon($0, color: f.color("color", default: .role("accent", alpha: 1)), fill: f.bool("fill", default: true), width: width(&f))
            }
        case "circle":
            if let c = f.point("center"), let r = f.int("r", "radius", range: 0...DrawLimits.radius, required: true) {
                command = .circle(c, radius: r, color: f.color("color", default: .role("accent", alpha: 1)), fill: f.bool("fill", default: true), width: width(&f))
            } else { command = nil }
        case "ring", "arc":
            if let c = f.point("center"), let r = f.int("r", "radius", range: 0...DrawLimits.radius, required: true) {
                command = .ring(c, radius: r, thickness: f.number("thickness", "width", default: 4, range: 0.5...100)!,
                                start: f.number("start", default: 0, range: -720...720)!, end: f.number("end", default: 360, range: -720...720)!,
                                color: f.color("color", default: .role("accent", alpha: 1)))
            } else { command = nil }
        case "text", "label":
            if let s = f.string("text", required: true), let p = f.point() {
                command = .text(s, at: p, font: f.font(default: .body), color: f.color("color", default: .role("text", alpha: 1)),
                                align: f.align(), maxWidth: f.int("maxWidth", "max_width", range: 1...2000))
            } else { command = nil }
        case "paragraph", "textbox":
            if let s = f.string("text", required: true, limit: DrawLimits.paragraphLength), let r = f.rect() {
                command = .paragraph(s, in: r, font: f.font(default: .label), color: f.color("color", default: .role("text", alpha: 1)),
                                     align: f.align(), lineSpacing: f.int("lineSpacing", "line_spacing", default: 0, range: -4...40)!,
                                     maxLines: f.int("maxLines", "max_lines", range: 1...100))
            } else { command = nil }
        case "panel":
            command = f.rect().map { .panel($0, title: f.string("title", limit: 60), tone: f.tone(), highlighted: f.bool("highlighted", default: false)) }
        case "button":
            if let r = f.rect(), let label = f.string("label", "text", required: true, limit: 40) {
                command = .button(r, label: label, tone: f.tone())
            } else { command = nil }
        case "bar", "progress":
            if let r = f.rect(), let v = f.number("value", range: 0...1, required: true) {
                command = .bar(r, value: v, tone: f.tone(), segments: f.int("segments", default: 20, range: 1...100)!)
            } else { command = nil }
        case "sparkline", "chart":
            if let r = f.rect(), let v = f.values() {
                command = .sparkline(r, values: v, tone: f.tone(), max: f.number("max"))
            } else { command = nil }
        case "gauge":
            if let c = f.point("center"), let r = f.int("r", "radius", range: 4...DrawLimits.radius, required: true),
               let v = f.number("value", range: 0...1, required: true) {
                command = .gauge(c, radius: r, value: v, tone: f.tone(), thickness: f.number("thickness", default: 5, range: 1...60)!,
                                 label: f.string("label", limit: 12))
            } else { command = nil }
        case "badge", "tag":
            if let p = f.point(), let s = f.string("text", required: true, limit: 40) {
                command = .badge(p, text: s, tone: f.tone())
            } else { command = nil }
        case "dot", "led":
            command = f.point().map { .dot($0, tone: f.tone(), pulsing: f.bool("pulsing", default: false)) }
        case "stat":
            if let p = f.point(), let label = f.string("label", required: true, limit: 40), let value = f.string("value", required: true, limit: 40) {
                command = .stat(p, label: label, value: value, tone: f.tone())
            } else { command = nil }
        case "image":
            command = parseImage(&f)
        case "pixels", "pixelart":
            command = parsePixels(&f)
        case "scanlines":
            command = .scanlines(f.rect(required: false), opacity: f.number("opacity", default: 0.18, range: 0...1)!)
        default:
            issues.append("unknown op \"\(op)\"; known ops: clear, background, header, rect, gradient, line, polyline, polygon, circle, ring, text, paragraph, panel, button, bar, sparkline, gauge, badge, dot, stat, image, pixels, scanlines")
            return nil
        }
        if command != nil { f.reportUnknownKeys() }
        issues += f.issues
        return command
    }

    private static func parseImage(_ f: inout FieldReader) -> DrawCommand? {
        guard let (key, v) = f.value("png", "data") else {
            f.issues.append("missing png (base64 PNG data)")
            return nil
        }
        guard var b64 = v.string else {
            f.issues.append("\(key) must be a base64 string")
            return nil
        }
        if b64.hasPrefix("data:"), let comma = b64.firstIndex(of: ",") { b64 = String(b64[b64.index(after: comma)...]) }
        guard let data = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) else {
            f.issues.append("\(key) is not valid base64")
            return nil
        }
        let bitmap: Bitmap
        do {
            bitmap = try Bitmap(png: data)
        } catch {
            f.issues.append("\(error)")
            return nil
        }
        let fitName = f.string("fit", limit: 10)?.lowercased() ?? "contain"
        guard let fit = ImageFit(rawValue: fitName) else {
            f.issues.append("fit must be contain, cover, stretch or none")
            return nil
        }
        let natural = Rect(0, 0, bitmap.width, bitmap.height)
        let at = f.object["x"] != nil || f.object["y"] != nil
        let rect: Rect
        if f.object["w"] != nil || f.object["width"] != nil || f.object["rect"] != nil {
            guard let r = f.rect() else { return nil }
            rect = r
        } else if at, let p = f.point() {
            rect = fit == .none ? Rect(p.x, p.y, bitmap.width, bitmap.height) : Rect(p.x, p.y, Display.width - p.x, Display.height - p.y)
        } else {
            rect = fit == .none ? natural : Display.bounds
        }
        // Resolve the fit now so the stored bitmap is at most screen sized.
        let placed = placeImage(bitmap, in: rect, fit: fit)
        return .image(placed.bitmap, in: placed.rect, fit: fit)
    }

    /// Scales and crops `bitmap` for `rect` so drawing is a plain blit.
    static func placeImage(_ bitmap: Bitmap, in rect: Rect, fit: ImageFit) -> (bitmap: Bitmap, rect: Rect) {
        guard bitmap.width > 0, bitmap.height > 0, rect.w > 0, rect.h > 0 else { return (Bitmap(width: 0, height: 0), rect) }
        let sw = Double(bitmap.width), sh = Double(bitmap.height)
        switch fit {
        case .none:
            let visible = Rect(0, 0, min(bitmap.width, Display.width * 2), min(bitmap.height, Display.height * 2))
            return (bitmap.cropped(visible), Rect(rect.x, rect.y, visible.w, visible.h))
        case .stretch:
            let w = min(rect.w, Display.width * 2), h = min(rect.h, Display.height * 2)
            return (bitmap.scaled(width: w, height: h), Rect(rect.x, rect.y, w, h))
        case .contain:
            let s = min(Double(rect.w) / sw, Double(rect.h) / sh)
            let w = max(1, Int((sw * s).rounded())), h = max(1, Int((sh * s).rounded()))
            let scaled = (w == bitmap.width && h == bitmap.height) ? bitmap : bitmap.scaled(width: min(w, Display.width * 2), height: min(h, Display.height * 2))
            return (scaled, Rect(rect.x + (rect.w - scaled.width) / 2, rect.y + (rect.h - scaled.height) / 2, scaled.width, scaled.height))
        case .cover:
            let s = max(Double(rect.w) / sw, Double(rect.h) / sh)
            // Crop the source first so we never scale more than we show.
            let cw = min(bitmap.width, max(1, Int((Double(rect.w) / s).rounded())))
            let ch = min(bitmap.height, max(1, Int((Double(rect.h) / s).rounded())))
            let crop = bitmap.cropped(Rect((bitmap.width - cw) / 2, (bitmap.height - ch) / 2, cw, ch))
            let w = min(rect.w, Display.width * 2), h = min(rect.h, Display.height * 2)
            return (crop.scaled(width: w, height: h), Rect(rect.x, rect.y, w, h))
        }
    }

    private static func parsePixels(_ f: inout FieldReader) -> DrawCommand? {
        guard let p = f.point() else { return nil }
        let scale = f.int("scale", "size", default: 4, range: 1...40)!
        guard let (_, rowsValue) = f.value("rows") else {
            f.issues.append("missing rows (array of strings, one character per pixel)")
            return nil
        }
        guard let rows = rowsValue.array?.compactMap(\.string), !rows.isEmpty else {
            f.issues.append("rows must be a non-empty array of strings")
            return nil
        }
        var palette: [Character: ColorSpec] = [:]
        if let (_, pv) = f.value("palette") {
            guard let o = pv.object else {
                f.issues.append("palette must map single characters to colours, e.g. {\"#\": \"accent\"}")
                return nil
            }
            for (key, value) in o {
                guard key.count == 1, let ch = key.first else {
                    f.issues.append("palette key \"\(key)\" must be one character")
                    continue
                }
                guard let s = value.string, let c = ColorSpec.parse(s) else {
                    f.issues.append("palette colour for \"\(key)\" is not a colour")
                    continue
                }
                palette[ch] = c
            }
        } else {
            f.issues.append("no palette; using # and X as accent, + as accent2, o as warn")
            palette = ["#": .role("accent", alpha: 1), "X": .role("accent", alpha: 1), "+": .role("accent2", alpha: 1), "o": .role("warn", alpha: 1)]
        }
        var cut = rows
        if cut.count > DrawLimits.pixelRows { f.issues.append("only \(DrawLimits.pixelRows) rows are used"); cut = Array(cut.prefix(DrawLimits.pixelRows)) }
        if cut.contains(where: { $0.count > DrawLimits.pixelColumns }) {
            f.issues.append("rows are cut to \(DrawLimits.pixelColumns) characters")
            cut = cut.map { String($0.prefix(DrawLimits.pixelColumns)) }
        }
        return .pixels(p, scale: scale, rows: cut, palette: palette)
    }
}

// MARK: - Encoding

extension DrawCommand: Codable {
    public init(from decoder: Decoder) throws {
        let json = try JSONValue(from: decoder)
        var issues: [String] = []
        guard let command = DrawCommand.parse(json, issues: &issues) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: issues.joined(separator: "; ")))
        }
        self = command
    }

    public func encode(to encoder: Encoder) throws {
        try json.encode(to: encoder)
    }

    private static func rectJSON(_ r: Rect) -> [(String, JSONValue?)] {
        [("x", JSONValue(r.x)), ("y", JSONValue(r.y)), ("w", JSONValue(r.w)), ("h", JSONValue(r.h))]
    }

    private static func pointJSON(_ p: Point) -> JSONValue { [JSONValue(p.x), JSONValue(p.y)] }

    private static func alignName(_ a: TextAlign) -> String {
        switch a {
        case .left: return "left"
        case .center: return "center"
        case .right: return "right"
        }
    }

    /// The command as JSON in canonical form (re-parses to an equal command).
    public var json: JSONValue {
        var fields: [(String, JSONValue?)] = [("op", .string(op))]
        switch self {
        case .clear(let c): fields.append(("color", .string(c.text)))
        case .background: break
        case let .header(title, trailing): fields += [("title", .string(title)), ("trailing", trailing.map { .string($0) })]
        case let .rect(r, color, fill, width, radius, chamfer):
            fields += Self.rectJSON(r) + [("color", .string(color.text)), ("fill", .bool(fill)), ("width", JSONValue(width)),
                                          ("radius", JSONValue(radius)), ("chamfer", JSONValue(chamfer))]
        case let .gradient(r, from, to, horizontal):
            fields += Self.rectJSON(r) + [("from", .string(from.text)), ("to", .string(to.text)), ("horizontal", .bool(horizontal))]
        case let .line(a, b, color, width):
            fields += [("from", Self.pointJSON(a)), ("to", Self.pointJSON(b)), ("color", .string(color.text)), ("width", .number(width))]
        case let .polyline(points, color, width, closed):
            fields += [("points", .array(points.map(Self.pointJSON))), ("color", .string(color.text)), ("width", .number(width)), ("closed", .bool(closed))]
        case let .polygon(points, color, fill, width):
            fields += [("points", .array(points.map(Self.pointJSON))), ("color", .string(color.text)), ("fill", .bool(fill)), ("width", .number(width))]
        case let .circle(c, radius, color, fill, width):
            fields += [("center", Self.pointJSON(c)), ("r", JSONValue(radius)), ("color", .string(color.text)), ("fill", .bool(fill)), ("width", .number(width))]
        case let .ring(c, radius, thickness, start, end, color):
            fields += [("center", Self.pointJSON(c)), ("r", JSONValue(radius)), ("thickness", .number(thickness)),
                       ("start", .number(start)), ("end", .number(end)), ("color", .string(color.text))]
        case let .text(s, p, font, color, align, maxWidth):
            fields += [("text", .string(s)), ("x", JSONValue(p.x)), ("y", JSONValue(p.y)), ("font", .string(font.rawValue)),
                       ("color", .string(color.text)), ("align", .string(Self.alignName(align))), ("maxWidth", maxWidth.map { JSONValue($0) })]
        case let .paragraph(s, r, font, color, align, spacing, maxLines):
            fields += Self.rectJSON(r) + [("text", .string(s)), ("font", .string(font.rawValue)), ("color", .string(color.text)),
                                          ("align", .string(Self.alignName(align))), ("lineSpacing", JSONValue(spacing)), ("maxLines", maxLines.map { JSONValue($0) })]
        case let .panel(r, title, tone, highlighted):
            fields += Self.rectJSON(r) + [("title", title.map { .string($0) }), ("tone", .string(Card.toneName(tone))), ("highlighted", .bool(highlighted))]
        case let .button(r, label, tone):
            fields += Self.rectJSON(r) + [("label", .string(label)), ("tone", .string(Card.toneName(tone)))]
        case let .bar(r, value, tone, segments):
            fields += Self.rectJSON(r) + [("value", .number(value)), ("tone", .string(Card.toneName(tone))), ("segments", JSONValue(segments))]
        case let .sparkline(r, values, tone, max):
            fields += Self.rectJSON(r) + [("values", .array(values.map { .number($0) })), ("tone", .string(Card.toneName(tone))), ("max", max.map { .number($0) })]
        case let .gauge(c, radius, value, tone, thickness, label):
            fields += [("center", Self.pointJSON(c)), ("r", JSONValue(radius)), ("value", .number(value)), ("tone", .string(Card.toneName(tone))),
                       ("thickness", .number(thickness)), ("label", label.map { .string($0) })]
        case let .badge(p, text, tone):
            fields += [("x", JSONValue(p.x)), ("y", JSONValue(p.y)), ("text", .string(text)), ("tone", .string(Card.toneName(tone)))]
        case let .dot(p, tone, pulsing):
            fields += [("x", JSONValue(p.x)), ("y", JSONValue(p.y)), ("tone", .string(Card.toneName(tone))), ("pulsing", .bool(pulsing))]
        case let .stat(p, label, value, tone):
            fields += [("x", JSONValue(p.x)), ("y", JSONValue(p.y)), ("label", .string(label)), ("value", .string(value)), ("tone", .string(Card.toneName(tone)))]
        case let .image(bitmap, r, _):
            fields += Self.rectJSON(r) + [("fit", .string("stretch")), ("png", .string(PNG.encode(bitmap).base64EncodedString()))]
        case let .pixels(p, scale, rows, palette):
            var pal: [String: JSONValue] = [:]
            for (k, v) in palette { pal[String(k)] = .string(v.text) }
            fields += [("x", JSONValue(p.x)), ("y", JSONValue(p.y)), ("scale", JSONValue(scale)), ("rows", .array(rows.map { .string($0) })), ("palette", .object(pal))]
        case let .scanlines(r, opacity):
            if let r { fields += Self.rectJSON(r) }
            fields.append(("opacity", .number(opacity)))
        }
        return .object(fields)
    }
}

// MARK: - Execution

extension DrawCommand {
    /// Rough count of pixel operations, used to cap a drawing's total cost.
    var cost: Int {
        let screen = Display.width * Display.height
        func area(_ r: Rect) -> Int { r.intersection(Display.bounds).w * r.intersection(Display.bounds).h }
        switch self {
        case .clear, .background, .scanlines: return screen
        case .header: return screen / 4
        case .rect(let r, _, _, _, _, _), .gradient(let r, _, _, _): return area(r) + 16
        case .line(let a, let b, _, let w): return (abs(a.x - b.x) + Int(w) + 4) * (abs(a.y - b.y) + Int(w) + 4)
        case .polyline(let ps, _, let w, _), .polygon(let ps, _, _, let w):
            var total = screen / 8
            for i in 1..<max(2, ps.count) where i < ps.count {
                total += (abs(ps[i].x - ps[i - 1].x) + Int(w) + 4) * (abs(ps[i].y - ps[i - 1].y) + Int(w) + 4)
            }
            return total
        case .circle(_, let r, _, _, let w), .ring(_, let r, let w, _, _, _): return (2 * r + Int(w) + 4) * (2 * r + Int(w) + 4)
        case .text(let s, _, _, _, _, _): return s.count * 600
        case .paragraph(let s, let r, _, _, _, _, _): return s.count * 300 + area(r)
        case .panel(let r, _, _, let highlighted): return area(r) * 2 + (highlighted ? screen * 12 : 0)
        case .button(let r, _, _): return area(r) * 2
        case .bar(let r, _, _, _), .sparkline(let r, _, _, _): return area(r) * 2
        case .gauge(_, let r, _, _, _, _): return (2 * r + 10) * (2 * r + 10) * 3 + screen * 12
        case .badge, .dot, .stat: return 4000
        case .image(let b, _, _): return b.width * b.height
        case .pixels(_, let scale, let rows, _): return rows.reduce(0) { $0 + $1.count } * scale * scale
        }
    }

    /// The part of the plane worth drawing lines in: the screen plus a margin
    /// for stroke width. Lines are clipped to it first because `Canvas.line`
    /// walks its whole bounding box.
    static let lineBounds = Rect(-40, -40, Display.width + 80, Display.height + 80)

    /// Clips segment a-b to `lineBounds` (Liang-Barsky). Nil if fully outside.
    static func clipLine(_ a: Point, _ b: Point) -> (Point, Point)? {
        let r = lineBounds
        var t0 = 0.0, t1 = 1.0
        let dx = Double(b.x - a.x), dy = Double(b.y - a.y)
        let checks: [(Double, Double)] = [
            (-dx, Double(a.x - r.x)), (dx, Double(r.maxX - a.x)),
            (-dy, Double(a.y - r.y)), (dy, Double(r.maxY - a.y)),
        ]
        for (p, q) in checks {
            if p == 0 {
                if q < 0 { return nil }
            } else {
                let t = q / p
                if p < 0 { if t > t1 { return nil } else if t > t0 { t0 = t } } else { if t < t0 { return nil } else if t < t1 { t1 = t } }
            }
        }
        let p0 = Point(a.x + Int((t0 * dx).rounded()), a.y + Int((t0 * dy).rounded()))
        let p1 = Point(a.x + Int((t1 * dx).rounded()), a.y + Int((t1 * dy).rounded()))
        return (p0, p1)
    }

    static func safeLine(_ canvas: Canvas, _ a: Point, _ b: Point, _ color: Color, width: Double) {
        guard let (p, q) = clipLine(a, b) else { return }
        canvas.line(from: p, to: q, color, width: width)
    }

    /// Draws the command. All inputs were validated when it was parsed.
    public func execute(_ canvas: Canvas, _ context: RenderContext) {
        let theme = context.theme, fonts = context.fonts
        switch self {
        case .clear(let c):
            canvas.clear(c.resolve(theme))
        case .background:
            HUD.background(canvas, context)
        case let .header(title, trailing):
            HUD.header(canvas, context, title: title, trailing: trailing)
        case let .rect(r, color, fill, width, radius, chamfer):
            let c = color.resolve(theme)
            if fill {
                if chamfer > 0 { canvas.fillChamfered(r, cut: chamfer, c) } else if radius > 0 { canvas.fillRounded(r, radius: radius, c) } else { canvas.fill(r, c) }
            } else if chamfer > 0, r.w > 1, r.h > 1 {
                // strokeChamfered draws with Canvas.line, so keep it near the screen.
                if r.intersection(Self.lineBounds) == r { canvas.strokeChamfered(r, cut: chamfer, c, width: Double(width)) } else { canvas.stroke(r, c, width: width) }
            } else {
                canvas.stroke(r, c, width: width)
            }
        case let .gradient(r, from, to, horizontal):
            canvas.gradient(r, from: from.resolve(theme), to: to.resolve(theme), horizontal: horizontal)
        case let .line(a, b, color, width):
            Self.safeLine(canvas, a, b, color.resolve(theme), width: width)
        case let .polyline(points, color, width, closed):
            let c = color.resolve(theme)
            for i in 1..<points.count { Self.safeLine(canvas, points[i - 1], points[i], c, width: width) }
            if closed, let first = points.first, let last = points.last { Self.safeLine(canvas, last, first, c, width: width) }
        case let .polygon(points, color, fill, width):
            let c = color.resolve(theme)
            if fill {
                canvas.fillPolygon(points, c)
            } else {
                for i in points.indices { Self.safeLine(canvas, points[i], points[(i + 1) % points.count], c, width: width) }
            }
        case let .circle(center, radius, color, fill, width):
            guard Self.near(center, radius) else { return }
            let c = color.resolve(theme)
            if fill {
                canvas.fillCircle(center: center, radius: Double(radius), c)
            } else {
                canvas.ring(center: center, radius: Double(radius), thickness: width, startDegrees: 0, endDegrees: 360, c)
            }
        case let .ring(center, radius, thickness, start, end, color):
            guard Self.near(center, radius) else { return }
            canvas.ring(center: center, radius: Double(radius), thickness: thickness, startDegrees: start, endDegrees: end, color.resolve(theme))
        case let .text(s, p, font, color, align, maxWidth):
            canvas.text(s, at: p, font: font.font(fonts), color.resolve(theme), align: align, maxWidth: maxWidth)
        case let .paragraph(s, r, font, color, align, spacing, maxLines):
            guard r.w > 0, r.h > 0 else { return }
            canvas.paragraph(s, in: r, font: font.font(fonts), color.resolve(theme), align: align, lineSpacing: spacing, maxLines: maxLines)
        case let .panel(r, title, tone, highlighted):
            guard r.w > 12, r.h > 12, r.intersection(Self.lineBounds) == r else { return }
            HUD.panel(canvas, context, r, title: title, tone: tone, highlighted: highlighted)
        case let .button(r, label, tone):
            guard r.w > 14, r.h > 14, r.intersection(Self.lineBounds) == r else { return }
            HUD.button(canvas, context, r, label: label, tone: tone)
        case let .bar(r, value, tone, segments):
            guard r.w > 0, r.h > 0 else { return }
            HUD.bar(canvas, context, r.intersection(Self.lineBounds), value: value, tone: tone, segments: min(segments, max(1, r.w / 2)))
        case let .sparkline(r, values, tone, max):
            guard r.intersection(Self.lineBounds) == r else { return }
            HUD.sparkline(canvas, context, r, values: values, tone: tone, maxValue: max)
        case let .gauge(center, radius, value, tone, thickness, label):
            guard Self.near(center, radius) else { return }
            HUD.gauge(canvas, context, center: center, radius: Double(radius), value: value, tone: tone, thickness: thickness)
            if let label {
                let font = radius >= 34 ? fonts.titleLarge : fonts.label
                canvas.text(label, at: Point(center.x, center.y - font.lineHeight / 2), font: font, theme.text, align: .center)
            }
        case let .badge(p, text, tone):
            HUD.badge(canvas, context, at: p, text: text, tone: tone)
        case let .dot(p, tone, pulsing):
            guard Self.near(p, 8) else { return }
            HUD.dot(canvas, context, center: p, tone: tone, pulsing: pulsing)
        case let .stat(p, label, value, tone):
            HUD.stat(canvas, context, at: p, label: label, value: value, tone: tone)
        case let .image(bitmap, r, _):
            canvas.draw(bitmap, at: Point(r.x, r.y))
        case let .pixels(origin, scale, rows, palette):
            var resolved: [Character: Color] = [:]
            for (k, v) in palette { resolved[k] = v.resolve(theme) }
            for (row, line) in rows.enumerated() {
                let y = origin.y + row * scale
                if y >= Display.height * 2 || y + scale < 0 { continue }
                for (col, ch) in line.enumerated() {
                    guard let c = resolved[ch] else { continue }
                    canvas.fill(Rect(origin.x + col * scale, y, scale, scale), c)
                }
            }
        case let .scanlines(r, opacity):
            canvas.scanlines(r, opacity: opacity)
        }
    }

    /// Whether a round shape at `center` with `radius` can touch the screen.
    static func near(_ center: Point, _ radius: Int) -> Bool {
        center.x + radius >= -8 && center.x - radius <= Display.width + 8 && center.y + radius >= -8 && center.y - radius <= Display.height + 8
    }
}

extension DrawProgram {
    /// Draws every command in order, stopping when the cost budget runs out.
    /// Returns problems found while drawing (only budget overruns today).
    @discardableResult
    public func execute(_ canvas: Canvas, _ context: RenderContext) -> [DrawIssue] {
        var spent = 0
        for (i, command) in commands.enumerated() {
            spent += command.cost
            if spent > DrawLimits.budget {
                return [DrawIssue(index: i, op: command.op, message: "drawing too expensive; stopped here (\(commands.count - i) commands not drawn)")]
            }
            command.execute(canvas, context)
        }
        return []
    }
}
