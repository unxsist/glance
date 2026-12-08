import Foundation
import GlanceControl
import GlanceCore

/// One thing the checker found, with how much it matters.
public struct CheckProblem: Equatable, Sendable, CustomStringConvertible {
    public enum Severity: String, Sendable, Comparable {
        /// Worth knowing; does not stop a page.
        case note
        /// Looks wrong; the agent is asked to fix it, but the page may be kept.
        case warning
        /// The page is broken or unreadable; it is not offered until fixed.
        case error

        public static func < (a: Severity, b: Severity) -> Bool {
            let order: [Severity] = [.note, .warning, .error]
            return order.firstIndex(of: a)! < order.firstIndex(of: b)!
        }
    }

    public var severity: Severity
    /// A short machine name: `crash`, `blank`, `overlap`, `clipped`, ...
    public var code: String
    /// One sentence a person (and the agent) can act on.
    public var message: String

    public init(_ severity: Severity, _ code: String, _ message: String) {
        self.severity = severity
        self.code = code
        self.message = message
    }

    public var description: String { "\(severity.rawValue.uppercased()) \(code): \(message)" }
}

/// Layout checks on a drawing, without rendering: text that runs off the
/// screen or under the page dots, text boxes that overlap, glyphs a font
/// does not have (the numeral faces only have digits), unreadably small
/// text, touch targets under 44 px, things under the "needs you" marker.
/// These are the mistakes a model makes most and sees least in a preview.
public enum WidgetLint {
    /// A text box on the screen and where it came from, for messages.
    struct Box {
        var rect: Rect
        var text: String
        var index: Int
    }

    public static func check(_ program: DrawProgram, fonts: Fonts) -> [CheckProblem] {
        var problems: [CheckProblem] = []
        var boxes: [Box] = []
        var hexColors = Set<String>()
        var hasHeader = false
        var textCount = 0
        let screen = Rect(0, 0, Display.width, Display.height)

        func quote(_ s: String) -> String { "\"" + (s.count > 24 ? String(s.prefix(23)) + "…" : s) + "\"" }
        func color(_ c: ColorSpec) {
            if case .rgba = c { hexColors.insert(c.text) }
        }

        for (i, command) in program.commands.enumerated() {
            switch command {
            case .header(let title, let trailing):
                hasHeader = true
                boxes.append(Box(rect: Rect(0, 0, Display.width, 22), text: "header " + title + (trailing.map { " / " + $0 } ?? ""), index: i))
                if let trailing, fonts.small.width(of: trailing) > 120 {
                    problems.append(CheckProblem(.warning, "header", "The header's trailing text \(quote(trailing)) is long; keep it under about 16 characters."))
                }
            case .text(let text, let at, let role, let c, let align, let maxWidth):
                color(c)
                guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                textCount += 1
                let font = role.font(fonts)
                var width = font.width(of: text)
                if let maxWidth, width > maxWidth {
                    width = maxWidth
                    problems.append(CheckProblem(.note, "truncated", "Text \(quote(text)) is cut to fit maxWidth \(maxWidth) and ends in \"…\"."))
                }
                let x: Int
                switch align {
                case .left: x = at.x
                case .center: x = at.x - width / 2
                case .right: x = at.x - width
                }
                let rect = Rect(x, at.y, width, font.lineHeight)
                boxes.append(Box(rect: rect, text: text, index: i))
                check(rect: rect, label: "Text \(quote(text))", screen: screen, into: &problems)
                let missing = Set(text.unicodeScalars.filter { $0 != " " && !font.has($0) }.map { String($0) })
                if !missing.isEmpty {
                    let sample = missing.sorted().prefix(6).joined()
                    let hint = role == .numeral || role == .numeralHuge ? " The numeral faces only have digits and :.%$-+/." : ""
                    problems.append(CheckProblem(.error, "glyphs", "Font \(role.rawValue) has no glyphs for \(quote(sample)) in \(quote(text)); they would not show.\(hint)"))
                }
                if role == .tiny, text.count > 3, !text.allSatisfy({ $0.isNumber || $0.isUppercase || $0 == " " || $0.isPunctuation }) {
                    problems.append(CheckProblem(.warning, "small-text", "Text \(quote(text)) uses the tiny font (8 px), which is hard to read on a 2.4\" panel; use small or bigger."))
                }
            case .paragraph(let text, let rect, _, let c, _, _, _):
                color(c)
                textCount += 1
                boxes.append(Box(rect: rect, text: text, index: i))
                check(rect: rect, label: "Paragraph \(quote(text))", screen: screen, into: &problems)
            case .stat(let p, let label, let value, _):
                textCount += 1
                let w = max(fonts.tiny.width(of: label.uppercased()), fonts.heading.width(of: value))
                let rect = Rect(p.x, p.y, w, 9 + fonts.heading.lineHeight)
                boxes.append(Box(rect: rect, text: label + " " + value, index: i))
                check(rect: rect, label: "Stat \(quote(label))", screen: screen, into: &problems)
            case .badge(let p, let text, _):
                textCount += 1
                let rect = Rect(p.x, p.y, fonts.tiny.width(of: text.uppercased()) + 8, fonts.tiny.lineHeight + 4)
                boxes.append(Box(rect: rect, text: text, index: i))
                check(rect: rect, label: "Badge \(quote(text))", screen: screen, into: &problems)
            case .button(let rect, let label, _):
                textCount += label.isEmpty ? 0 : 1
                check(rect: rect, label: "Button \(quote(label))", screen: screen, into: &problems)
                if rect.h < 44 {
                    problems.append(CheckProblem(.warning, "touch-target", "Button \(quote(label)) is \(rect.h) px tall; make touch targets at least 44 px."))
                }
                if fonts.labelBold.width(of: label.uppercased()) > rect.w - 12 {
                    problems.append(CheckProblem(.error, "clipped", "Button \(quote(label)) is too narrow for its label (\(rect.w) px)."))
                }
            case .rect(_, let c, _, _, _, _), .line(_, _, let c, _), .polyline(_, let c, _, _), .polygon(_, let c, _, _),
                 .circle(_, _, let c, _, _), .ring(_, _, _, _, _, let c), .clear(let c):
                color(c)
            case .gradient(_, let a, let b, _):
                color(a)
                color(b)
            default:
                break
            }
        }

        // Overlapping text: the commonest layout bug, and easy to miss in a
        // small preview. A copy of the same text (a glow or a shadow) is fine.
        var reported = 0
        outer: for a in 0..<boxes.count {
            for b in (a + 1)..<boxes.count {
                let p = boxes[a], q = boxes[b]
                if p.text == q.text { continue }
                // Text drawn deliberately inside the header strip sits on it.
                if p.text.hasPrefix("header ") && q.rect.maxY <= 22 && !q.text.hasPrefix("header ") { continue }
                let ix = min(p.rect.maxX, q.rect.maxX) - max(p.rect.x, q.rect.x)
                let iy = min(p.rect.maxY, q.rect.maxY) - max(p.rect.y, q.rect.y)
                // Font boxes include some air; a couple of pixels is not a collision.
                guard ix > 2, iy > 3 else { continue }
                let what = p.text.hasPrefix("header ") ? "the header" : "\"\(short(p.text))\""
                problems.append(CheckProblem(.error, "overlap", "\"\(short(q.text))\" (command \(q.index)) overlaps \(what) (command \(p.index)) by \(ix)x\(iy) px."))
                reported += 1
                if reported >= 6 { break outer }
            }
        }

        // The deck's "needs you" marker covers the top-right corner while an
        // agent waits; only the header belongs there.
        let marker = Rect(Display.width - 44, 0, 44, 30)
        for box in boxes where !box.text.hasPrefix("header ") && box.rect.overlaps(marker) {
            problems.append(CheckProblem(.warning, "marker", "\"\(short(box.text))\" sits under the top-right corner, where the \"needs you\" marker appears; keep content below y=30 there."))
            break
        }
        if !hasHeader {
            problems.append(CheckProblem(.warning, "style", "No header: Glance pages start with draw.header(TITLE, trailing) so they read as one product."))
        }
        if textCount == 0 {
            problems.append(CheckProblem(.warning, "style", "The page has no text at all; most pages need at least a title and a value."))
        }
        if hexColors.count > 3 {
            problems.append(CheckProblem(.warning, "colors", "\(hexColors.count) hard-coded hex colours; use theme roles (accent, ok, warn, dim, ...) so the page follows the board's theme."))
        }
        if !program.issues.isEmpty {
            let sample = program.issues.prefix(3).map(\.description).joined(separator: "; ")
            problems.append(CheckProblem(.warning, "commands", "\(program.issues.count) draw command problem(s): \(sample)"))
        }
        return problems
    }

    static func short(_ s: String) -> String { s.count > 24 ? String(s.prefix(23)) + "…" : s }

    static func check(rect: Rect, label: String, screen: Rect, into problems: inout [CheckProblem]) {
        let off = max(0, screen.x - rect.x, rect.maxX - screen.maxX, screen.y - rect.y, rect.maxY - screen.maxY)
        if off > 2 {
            problems.append(CheckProblem(.error, "clipped", "\(label) runs \(off) px off the screen (box \(rect.x),\(rect.y) \(rect.w)x\(rect.h)); the screen is 320x240."))
        } else if rect.maxY > Display.height - 4, rect.y < Display.height - 4 {
            problems.append(CheckProblem(.warning, "page-dots", "\(label) reaches into the bottom 4 px, where the page dots are drawn."))
        }
    }
}

extension Rect {
    func overlaps(_ o: Rect) -> Bool {
        x < o.maxX && o.x < maxX && y < o.maxY && o.y < maxY
    }
}
