import Foundation
import GlanceCore

/// The page agents push cards to: the selected card large, the rest of the
/// stack peeking out underneath. Swipe up for older cards, down for newer.
/// Tap a question's option to answer it; tap any other card, or long-press
/// any card, to dismiss it.
public final class AgentFeedScreen: Screen {
    public static let screenID = "agent-feed"
    public let id = AgentFeedScreen.screenID
    public let title = "AGENTS"
    public let feed: AgentFeed
    private var pressed: Point?

    public init(feed: AgentFeed = AgentFeed()) {
        self.feed = feed
    }

    public var framesPerSecond: Int {
        guard let card = feed.current else { return 0 }
        switch card.kind {
        case .progress where card.value == nil: return 8   // indeterminate sweep
        case .question where card.expires != nil: return 2  // countdown
        default: return 0
        }
    }

    public func setPressed(_ point: Point?) { pressed = point }

    // MARK: Layout

    static let cardRect = Rect(8, 27, 304, 196)
    static let peek = 4

    /// Hit areas of a question card's options, in screen coordinates.
    static func optionRects(count: Int, in content: Rect) -> [Rect] {
        guard count > 0 else { return [] }
        let gap = 6, height = 44
        let rows = count <= 2 ? 1 : 2
        let bottom = content.maxY - footerHeight - 3
        let area = Rect(content.x, bottom - rows * height - (rows - 1) * gap, content.w, rows * height + (rows - 1) * gap)
        var rects: [Rect] = []
        let perRow = count == 3 ? [2, 1] : (count == 4 ? [2, 2] : [count])
        for (row, n) in perRow.enumerated() {
            let w = (area.w - gap * (n - 1)) / n
            for col in 0..<n {
                rects.append(Rect(area.x + col * (w + gap), area.y + row * (height + gap), w, height))
            }
        }
        return rects
    }

    /// Where card content goes. Fixed rather than taken from `HUD.panel`, so
    /// drawing and hit-testing agree whatever frame art the panel uses.
    static let contentRect = Rect(cardRect.x + 10, cardRect.y + 18, cardRect.w - 20, cardRect.h - 30)
    /// Bottom strip of the content: age on the left, countdown on the right.
    static let footerHeight = 9

    // MARK: Drawing

    public func draw(_ canvas: Canvas, _ context: RenderContext) {
        let theme = context.theme
        HUD.background(canvas, context)
        let count = feed.cards.count
        HUD.header(canvas, context, title: "Agent feed", trailing: count == 0 ? nil : "\(feed.selected + 1)/\(count)")

        guard let card = feed.current else {
            drawEmpty(canvas, context)
            return
        }

        // The stack: up to two cards peek out under the selected one.
        let behind = min(2, count - feed.selected - 1)
        if behind > 0 {
            for k in stride(from: behind, through: 1, by: -1) {
                let r = Rect(AgentFeedScreen.cardRect.x + 6 * k, AgentFeedScreen.cardRect.y + AgentFeedScreen.peek * k,
                             AgentFeedScreen.cardRect.w - 12 * k, AgentFeedScreen.cardRect.h)
                let tone = feed.cards[feed.selected + k].tone.color(theme)
                canvas.fillChamfered(r, cut: 6, theme.panel.mixed(with: theme.background, 0.3 * Double(k)), corners: [.topLeft, .bottomRight])
                canvas.strokeChamfered(r, cut: 6, tone.faded(0.55 / Double(k)), corners: [.topLeft, .bottomRight])
            }
        }
        // Newer cards above: a thin hint along the header.
        if feed.selected > 0 {
            canvas.fill(Rect(AgentFeedScreen.cardRect.x + 12, 24, AgentFeedScreen.cardRect.w - 24, 1), theme.accent.faded(0.5))
        }

        let caption = [card.source, card.kind == .image ? card.title : Self.kindLabel(card)].compactMap { $0 }.joined(separator: " · ")
        let urgent = card.kind == .question || card.tone == .danger
        HUD.panel(canvas, context, AgentFeedScreen.cardRect, title: caption, tone: card.tone, highlighted: urgent)
        var content = AgentFeedScreen.contentRect
        let footer = content.sliceBottom(AgentFeedScreen.footerHeight)
        if card.kind != .question {
            canvas.text(Self.age(card.updated, now: context.date), at: Point(footer.maxX, footer.y + 1), font: context.fonts.tiny, theme.textDim, align: .right)
        }

        switch card.kind {
        case .notification: drawNotification(card, canvas, context, content)
        case .progress: drawProgress(card, canvas, context, content)
        case .question: drawQuestion(card, canvas, context, content)
        case .metric: drawMetric(card, canvas, context, content)
        case .image: drawImage(card, canvas, context, content)
        }
    }

    private func drawEmpty(_ canvas: Canvas, _ context: RenderContext) {
        let theme = context.theme, fonts = context.fonts
        let r = Rect(30, 70, 260, 100)
        canvas.strokeChamfered(r, cut: 8, theme.edge, corners: [.topLeft, .bottomRight])
        canvas.text("NO CARDS", at: Point(r.midX, r.y + 20), font: fonts.titleLarge, theme.textDim, align: .center)
        canvas.paragraph(
            "Agents push notices, progress and questions here.", in: Rect(r.x + 16, r.y + 50, r.w - 32, 40),
            font: fonts.labelSmall, theme.textDim, align: .center
        )
    }

    /// Title, wrapped to at most `maxLines`. Returns the height used.
    @discardableResult
    private func heading(_ text: String, _ canvas: Canvas, _ context: RenderContext, _ rect: Rect, maxLines: Int, color: Color? = nil) -> Int {
        let font = context.fonts.heading
        let lines = min(maxLines, font.wrap(text, width: rect.w).count)
        canvas.paragraph(text, in: Rect(rect.x, rect.y, rect.w, lines * font.lineHeight), font: font, color ?? context.theme.text, maxLines: lines)
        return lines * font.lineHeight
    }

    private func drawIcon(_ card: Card, _ canvas: Canvas, _ context: RenderContext, _ rect: Rect) {
        let color = card.tone.color(context.theme)
        if let name = card.icon, context.assets.hasImage(name) {
            let image = context.assets.image(name).fitted(width: rect.w, height: rect.h, allowUpscale: true)
            canvas.draw(image, at: Point(rect.midX - image.width / 2, rect.midY - image.height / 2))
            return
        }
        // No art for this name: a tone-coloured plate with the initial.
        canvas.fillChamfered(rect, cut: 5, color.faded(0.18), corners: [.topLeft, .bottomRight])
        canvas.strokeChamfered(rect, cut: 5, color, corners: [.topLeft, .bottomRight])
        let letter = String((card.icon ?? card.source ?? card.title).prefix(1)).uppercased()
        let font = context.fonts.titleLarge
        canvas.text(letter, at: Point(rect.midX + 1, rect.midY - font.lineHeight / 2 + 1), font: font, color, align: .center)
    }

    private func drawNotification(_ card: Card, _ canvas: Canvas, _ context: RenderContext, _ content: Rect) {
        let theme = context.theme, fonts = context.fonts
        var area = content.inset(dx: 2, dy: 2)
        if card.icon != nil {
            drawIcon(card, canvas, context, Rect(area.x, area.y, 32, 32))
            area.x += 40
            area.w -= 40
        }
        let used = heading(card.title, canvas, context, area, maxLines: 2)
        _ = area.sliceTop(used + 4)
        if let body = card.body, !body.isEmpty {
            canvas.paragraph(body, in: area, font: fonts.label, theme.text.faded(0.85))
        }
    }

    private func drawProgress(_ card: Card, _ canvas: Canvas, _ context: RenderContext, _ content: Rect) {
        let theme = context.theme, fonts = context.fonts
        var area = content.inset(dx: 2, dy: 2)
        let done = (card.value ?? 0) >= 1
        let tone: HUD.Tone = done && card.tone == .accent ? .ok : card.tone
        let color = tone.color(theme)
        let used = heading(card.title, canvas, context, area, maxLines: 2)
        _ = area.sliceTop(used + 6)

        let big = fonts.displayLarge
        if let value = card.value {
            let pct = "\(Int((value * 100).rounded(.down)))%"
            canvas.text(pct, at: Point(area.x, area.y), font: big, color)
            if done { HUD.badge(canvas, context, at: Point(area.maxX - 46, area.y + 14), text: "done", tone: .ok) }
        } else {
            canvas.text("WORKING", at: Point(area.x, area.y + 8), font: fonts.titleLarge, color)
        }
        _ = area.sliceTop(big.lineHeight + 4)

        let barRect = area.sliceTop(12)
        if let value = card.value {
            HUD.bar(canvas, context, barRect, value: value, tone: tone, segments: 24)
        } else {
            // Indeterminate: a lit run of segments sweeping across.
            let segments = 24, gap = 1
            let w = max(1, (barRect.w - gap * (segments - 1)) / segments)
            let head = Int(context.time * 14) % (segments + 6)
            for i in 0..<segments {
                let lit = i <= head && i > head - 6
                canvas.fill(Rect(barRect.x + i * (w + gap), barRect.y, w, barRect.h), lit ? color.faded(Double(6 - (head - i)) / 6) : theme.edge.faded(0.6))
            }
        }
        _ = area.sliceTop(8)
        if let detail = card.detail, !detail.isEmpty {
            canvas.paragraph(detail, in: area, font: fonts.label, theme.textDim, maxLines: 2)
        }
    }

    private func drawQuestion(_ card: Card, _ canvas: Canvas, _ context: RenderContext, _ content: Rect) {
        let theme = context.theme, fonts = context.fonts
        let rects = AgentFeedScreen.optionRects(count: card.options.count, in: AgentFeedScreen.contentRect)
        let top = rects.first?.y ?? content.maxY
        var area = Rect(content.x + 2, content.y + 2, content.w - 4, top - content.y - 8)
        let used = heading(card.title, canvas, context, area, maxLines: card.body == nil ? 3 : 2, color: theme.text)
        _ = area.sliceTop(used + 2)
        if let body = card.body, !body.isEmpty, area.h >= fonts.labelSmall.lineHeight {
            canvas.paragraph(body, in: area, font: fonts.labelSmall, theme.textDim)
        }
        // Green and red are kept for yes/no style answers, so other options never look like them.
        let tones: [HUD.Tone] = [.accent, .accent2, .accent, .accent2]
        for (i, rect) in rects.enumerated() {
            let label = card.options[i]
            let tone = Self.optionTone(label) ?? (card.options.count == 1 ? card.tone : tones[i % tones.count])
            HUD.button(canvas, context, rect, label: label, tone: tone, pressed: pressed.map(rect.contains) ?? false)
        }
        // Countdown along the bottom edge.
        if let expires = card.expires {
            let footer = Rect(content.x, content.maxY, content.w, AgentFeedScreen.footerHeight)
            let total = max(1, expires.timeIntervalSince(card.created))
            let left = max(0, expires.timeIntervalSince(context.date))
            let bar = Rect(footer.x, footer.y + 3, footer.w - 34, 3)
            canvas.fill(bar, theme.edge.faded(0.6))
            canvas.fill(Rect(bar.x, bar.y, Int(Double(bar.w) * left / total), bar.h), (left < 10 ? theme.warn : theme.accent).faded(0.8))
            let secs = Int(left.rounded(.up))
            canvas.text(String(format: "%d:%02d", secs / 60, secs % 60), at: Point(footer.maxX, footer.y + 1),
                        font: fonts.tiny, theme.textDim, align: .right)
        }
    }

    private func drawMetric(_ card: Card, _ canvas: Canvas, _ context: RenderContext, _ content: Rect) {
        let theme = context.theme, fonts = context.fonts
        var area = content.inset(dx: 2, dy: 2)
        let color = card.tone.color(theme)
        let used = heading(card.title, canvas, context, area, maxLines: 1)
        _ = area.sliceTop(used + 2)

        let latest = card.values.last
        let big = fonts.displayLarge
        let valueText = latest.map(Self.format) ?? "—"
        let w = canvas.text(valueText, at: Point(area.x, area.y), font: big, color, maxWidth: area.w - 60)
        if let unit = card.unit {
            canvas.text(unit, at: Point(area.x + w + 6, area.y + big.ascent - fonts.label.ascent), font: fonts.label, theme.textDim)
        }
        if card.values.count > 1, let lo = card.values.min(), let hi = card.values.max() {
            let x = area.maxX
            canvas.text("MAX \(Self.format(hi))", at: Point(x, area.y + 6), font: fonts.tiny, theme.textDim, align: .right)
            canvas.text("MIN \(Self.format(lo))", at: Point(x, area.y + 18), font: fonts.tiny, theme.textDim, align: .right)
        }
        _ = area.sliceTop(big.lineHeight + 4)
        let chart = area.inset(dx: 0, dy: 2)
        guard card.values.count > 1, chart.h > 8 else { return }
        canvas.fill(Rect(chart.x, chart.maxY, chart.w, 1), theme.edge)
        if card.chart == "bars" {
            let lo = min(0, card.values.min() ?? 0), hi = max(card.values.max() ?? 1, lo + 0.0001)
            let n = card.values.count
            let slot = max(1, chart.w / n)
            let barW = max(1, slot - (slot > 4 ? 2 : 0))
            for (i, v) in card.values.enumerated() {
                let h = Int(Double(chart.h) * (v - lo) / (hi - lo))
                let x = chart.x + i * chart.w / n
                let last = i == n - 1
                canvas.fill(Rect(x, chart.maxY - h, barW, h), last ? color : color.faded(0.55))
            }
        } else {
            HUD.sparkline(canvas, context, chart, values: card.values.map { $0 - min(0, card.values.min() ?? 0) }, tone: card.tone)
        }
    }

    private func drawImage(_ card: Card, _ canvas: Canvas, _ context: RenderContext, _ content: Rect) {
        let theme = context.theme, fonts = context.fonts
        var area = content
        if let caption = card.body, !caption.isEmpty {
            let line = area.sliceBottom(fonts.label.lineHeight + 2)
            canvas.text(caption, at: Point(line.x + 2, line.y + 2), font: fonts.label, theme.text, maxWidth: line.w - 4)
        }
        guard let image = card.image else { return }
        let fitted = image.fitted(width: area.w, height: area.h, allowUpscale: image.width * 2 <= area.w && image.height * 2 <= area.h)
        let origin = Point(area.midX - fitted.width / 2, area.midY - fitted.height / 2)
        canvas.fill(Rect(origin.x - 1, origin.y - 1, fitted.width + 2, fitted.height + 2), theme.edge.faded(0.5))
        canvas.fill(Rect(origin.x, origin.y, fitted.width, fitted.height), theme.background)
        canvas.draw(fitted, at: origin)
    }

    // MARK: Touch

    public func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        switch gesture {
        case .swipe(.up, _):
            guard feed.selected < feed.cards.count - 1 else { return false }
            feed.selected += 1
            return true
        case .swipe(.down, _):
            guard feed.selected > 0 else { return false }
            feed.selected -= 1
            return true
        case .tap(let point):
            guard let card = feed.current else { return false }
            if card.kind == .question {
                let rects = AgentFeedScreen.optionRects(count: card.options.count, in: AgentFeedScreen.contentRect)
                guard let i = rects.firstIndex(where: { $0.contains(point) }) else { return false }
                feed.remove(card.id)
                feed.onAnswer?(card.id, i)
                return true
            }
            guard AgentFeedScreen.cardRect.contains(point) else { return false }
            dismiss(card)
            return true
        case .longPress(let point):
            guard let card = feed.current, AgentFeedScreen.cardRect.contains(point) else { return false }
            dismiss(card)
            return true
        default:
            return false
        }
    }

    private func dismiss(_ card: Card) {
        feed.remove(card.id)
        if card.kind == .question { feed.onAnswer?(card.id, nil) }
        feed.onDismiss?(card.id)
    }

    // MARK: Helpers

    static func kindLabel(_ card: Card) -> String {
        switch card.kind {
        case .notification: return "notice"
        case .progress: return (card.value ?? 0) >= 1 ? "done" : "progress"
        case .question: return "question"
        case .metric: return "metric"
        case .image: return "image"
        }
    }

    /// Yes/no style answers get the colour people expect.
    static func optionTone(_ label: String) -> HUD.Tone? {
        switch label.lowercased() {
        case "yes", "ok", "allow", "approve", "accept", "continue", "ship it", "merge", "go": return .ok
        case "no", "deny", "reject", "stop", "abort", "cancel": return .danger
        default: return nil
        }
    }

    static func age(_ date: Date, now: Date) -> String {
        let s = max(0, Int(now.timeIntervalSince(date)))
        if s < 5 { return "NOW" }
        if s < 60 { return "\(s)S AGO" }
        if s < 3600 { return "\(s / 60)M AGO" }
        if s < 86400 { return "\(s / 3600)H AGO" }
        return "\(s / 86400)D AGO"
    }

    static func format(_ v: Double) -> String {
        if abs(v) >= 10000 { return String(format: "%.1fk", v / 1000) }
        if v == v.rounded() { return String(Int(v)) }
        if abs(v) >= 100 { return String(format: "%.0f", v) }
        if abs(v) >= 10 { return String(format: "%.1f", v) }
        return String(format: "%.2f", v)
    }
}
