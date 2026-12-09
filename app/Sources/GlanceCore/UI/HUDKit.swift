import Foundation

/// Painted widgets on top of the basic HUD kit: icons, agent avatars, list
/// rows, toasts, modal sheets, footers, tabs and big numeral readouts. Like
/// the rest of `HUD`, each draws inside the rect it is given, reads colours
/// from `context.theme`, and falls back to code-drawn chrome when its art is
/// missing.
extension HUD {
    // MARK: Icons

    /// Every icon name in the set. Each exists at 24 and 16 px.
    public static let iconNames: [String] = [
        // Agent states
        "running", "idle", "needs-you", "done", "failed", "retrying",
        // Tool kinds
        "shell", "edit", "read", "search", "web", "think", "task",
        // Actions
        "allow", "deny", "stop", "send", "launch", "back", "more",
        // System
        "cpu", "memory", "network", "disk", "clock", "usb", "bolt", "cost",
        // Extras
        "agent", "settings", "lock", "bell", "temperature", "battery", "link", "sparkle",
        // Deck and media (icons_d, icons_e, icons_f)
        "play", "pause", "next", "previous", "volume", "mute", "mic", "mic-off", "camera", "camera-off", "music", "shuffle",
        "lamp", "power", "home", "browser", "git", "deploy", "timer", "folder", "code", "keyboard", "monitor", "brightness",
        "repeat", "record", "bug", "coffee", "chat", "mail", "calendar", "fan", "plug", "bulb", "headphones", "test",
        // 3D printing (icons_g)
        "printer", "nozzle", "bed", "chamber", "spool", "layers",
        // Aircraft seen from above, nose up (the overhead page turns them), and smart home (icons_h)
        "plane", "plane-light", "helicopter", "blinds", "garage", "thermostat", "unlock", "shield", "door", "motion", "drop", "tv",
    ]

    /// Draws icon `name` with its top-left at `point`. `size` is 24 (default)
    /// or 16; other sizes scale the nearest one.
    public static func icon(
        _ canvas: Canvas, _ context: RenderContext, _ name: String, at point: Point,
        size: Int = 24, tone: Tone = .accent
    ) {
        let source = size <= 16 ? 16 : 24
        let rect = Rect(point.x, point.y, size, size)
        if let image = art(context, "icon-\(name)-\(source)") {
            canvas.draw(image, in: rect, ramp: Ramp.glyph(tone.color(context.theme), theme: context.theme))
        } else {
            // Fallback: a chamfered tile with the name's initial.
            let color = tone.color(context.theme)
            canvas.strokeChamfered(rect.inset(1), cut: max(2, size / 6), color)
            let font = size <= 16 ? context.fonts.tiny : context.fonts.labelBold
            canvas.text(String(name.prefix(1)).uppercased(), at: Point(rect.midX, rect.midY - font.lineHeight / 2), font: font, color, align: .center)
        }
    }

    /// Draws icon `name` centred on `center`.
    public static func icon(_ canvas: Canvas, _ context: RenderContext, _ name: String, center: Point, size: Int = 24, tone: Tone = .accent) {
        icon(canvas, context, name, at: Point(center.x - size / 2, center.y - size / 2), size: size, tone: tone)
    }

    // MARK: Avatars

    /// Number of agent portraits.
    public static let avatarCount = 8

    /// A stable portrait index (0..<avatarCount) for an id such as a session
    /// id, so the same agent always gets the same face (FNV-1a hash).
    public static func avatarIndex(for id: String) -> Int {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in id.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return Int(hash % UInt64(avatarCount))
    }

    /// A stable tone for an id, so agents also differ in colour.
    public static func avatarTone(for id: String) -> Tone {
        [Tone.accent, .accent2, .ok, .accent, .accent2, .warn, .ok, .accent2][avatarIndex(for: id) % 8]
    }

    /// Draws the portrait for `id` in a round bezel filling the square `rect`
    /// (48 or 96 px look best). `tone` defaults to the id's own tone.
    public static func avatar(_ canvas: Canvas, _ context: RenderContext, id: String, _ rect: Rect, tone: Tone? = nil) {
        let tone = tone ?? avatarTone(for: id)
        let size = min(rect.w, rect.h)
        let square = Rect(rect.midX - size / 2, rect.midY - size / 2, size, size)
        let source = size > 56 ? 96 : 48
        let index = avatarIndex(for: id) + 1
        let theme = context.theme
        if let face = art(context, "avatar-\(index)-\(source)") {
            // The face sits inside the bezel's opening.
            let inner = square.inset(max(2, size / 12))
            canvas.draw(face, in: inner, ramp: ramp(tone, theme))
        } else {
            canvas.fillCircle(center: Point(square.midX, square.midY), radius: Double(size) / 2 - 2, theme.panel)
            let font = size > 40 ? context.fonts.display : context.fonts.labelBold
            canvas.text(String(id.prefix(1)).uppercased(), at: Point(square.midX, square.midY - font.lineHeight / 2), font: font, tone.color(theme), align: .center)
        }
        if let port = art(context, "port-\(source)") {
            canvas.draw(port, in: square, ramp: ramp(.dim, theme))
        } else {
            canvas.ring(center: Point(square.midX, square.midY), radius: Double(size) / 2 - 1.5, thickness: 2, startDegrees: 0, endDegrees: 360, theme.edge)
        }
    }

    // MARK: Rows

    /// What sits at the left end of a list row.
    public enum Leading: Sendable {
        case none
        case icon(String)
        /// An agent portrait, picked from this id.
        case avatar(String)
    }

    /// Recommended list row height: one title line plus a subtitle, and a
    /// comfortable touch target.
    public static let rowHeight = 44

    /// A list row: leading icon or avatar, a title, an optional subtitle and a
    /// trailing value. `highlighted` lights the frame (selection or "needs you").
    public static func row(
        _ canvas: Canvas, _ context: RenderContext, _ rect: Rect,
        title: String, subtitle: String? = nil, leading: Leading = .none, trailing: String? = nil,
        tone: Tone = .accent, highlighted: Bool = false
    ) {
        let theme = context.theme
        let fonts = context.fonts
        let lineTone: Tone = highlighted ? tone : .dim
        var content: Rect
        if let inner = frame(canvas, context, "row", rect, tone: highlighted ? tone : .accent) {
            content = inner
            if highlighted { _ = frame(canvas, context, "row", rect, tone: tone, opacity: 0.6) }
        } else {
            canvas.fillChamfered(rect, cut: 5, theme.panel.alpha(235), corners: [.topLeft, .bottomRight])
            canvas.strokeChamfered(rect, cut: 5, highlighted ? tone.color(theme) : theme.edge, corners: [.topLeft, .bottomRight])
            canvas.fill(Rect(rect.x + 2, rect.y + 6, 2, rect.h - 12), lineTone.color(theme))
            content = rect.inset(dx: 8, dy: 4)
        }
        switch leading {
        case .none:
            break
        case .icon(let name):
            let box = content.sliceLeft(min(content.h, 28))
            icon(canvas, context, name, center: Point(box.midX, box.midY), size: 24, tone: tone)
            _ = content.sliceLeft(4)
        case .avatar(let id):
            let side = min(content.h + 4, 48)
            avatar(canvas, context, id: id, Rect(content.x - 2, content.midY - side / 2, side, side))
            _ = content.sliceLeft(side + 2)
        }
        if let trailing {
            let font = fonts.labelBold
            let width = font.width(of: trailing)
            let box = content.sliceRight(width + 2)
            canvas.text(trailing, at: Point(box.maxX, box.midY - font.lineHeight / 2), font: font, highlighted ? tone.color(theme) : theme.text, align: .right)
            _ = content.sliceRight(4)
        }
        let titleFont = fonts.labelBold
        if let subtitle {
            let small = fonts.small
            let top = content.midY - (titleFont.lineHeight + small.lineHeight - 2) / 2
            canvas.text(title.uppercased(), at: Point(content.x, top), font: titleFont, theme.text, maxWidth: content.w)
            canvas.text(subtitle, at: Point(content.x, top + titleFont.lineHeight - 2), font: small, highlighted ? tone.color(theme) : theme.textDim, maxWidth: content.w)
        } else {
            canvas.text(title.uppercased(), at: Point(content.x, content.midY - titleFont.lineHeight / 2), font: titleFont, theme.text, maxWidth: content.w)
        }
    }

    // MARK: Overlays

    /// A banner with an icon and one line of text, e.g. "Agent finished".
    /// Pass a rect about 36 px tall; it is usually placed under the header.
    public static func toast(_ canvas: Canvas, _ context: RenderContext, _ rect: Rect, text: String, icon name: String? = nil, tone: Tone = .accent) {
        let theme = context.theme
        var content: Rect
        // The painted plate has an icon well at its left end, inside the padding.
        var well = Rect(rect.x, rect.y, rect.h, rect.h)
        if let inner = frame(canvas, context, "toast", rect, tone: tone) {
            content = inner
            well = Rect(rect.x + 2, rect.y, inner.x - rect.x - 4, rect.h)
        } else {
            canvas.fillChamfered(rect, cut: 6, theme.panel)
            canvas.strokeChamfered(rect, cut: 6, tone.color(theme))
            content = rect.inset(dx: 6, dy: 4)
            if name != nil { content = Rect(well.maxX + 2, content.y, content.maxX - well.maxX - 2, content.h) }
        }
        if let name {
            icon(canvas, context, name, center: Point(well.midX, well.midY), size: rect.h >= 30 ? 24 : 16, tone: tone)
        }
        let font = context.fonts.label
        canvas.text(text, at: Point(content.x, content.midY - font.lineHeight / 2), font: font, theme.text, maxWidth: content.w)
    }

    /// A modal sheet: dims everything already drawn, then draws a heavy frame
    /// with a title. Returns the content area for the sheet's body and buttons.
    @discardableResult
    public static func sheet(_ canvas: Canvas, _ context: RenderContext, _ rect: Rect, title: String? = nil, tone: Tone = .accent, dim: Bool = true) -> Rect {
        let theme = context.theme
        if dim {
            // One flat colour over the whole screen keeps the frame cheap to send.
            canvas.fill(canvas.bounds, theme.background.alpha(215))
        }
        var content: Rect
        if let inner = frame(canvas, context, "sheet", rect, tone: tone) {
            content = inner
        } else {
            canvas.fillChamfered(rect, cut: 10, theme.panel)
            canvas.strokeChamfered(rect, cut: 10, tone.color(theme), width: 2)
            content = rect.inset(10)
        }
        if let title {
            let font = context.fonts.title
            canvas.text(title.uppercased(), at: Point(content.x, content.y), font: font, tone.color(theme), maxWidth: content.w)
            _ = content.sliceTop(font.lineHeight + 4)
        }
        return content
    }

    /// Height of the footer strip.
    public static let footerHeight = 16

    /// A hint strip along the bottom of the screen, e.g. "HOLD TO STOP".
    /// Returns the area above it.
    @discardableResult
    public static func footer(_ canvas: Canvas, _ context: RenderContext, hint: String, trailing: String? = nil) -> Rect {
        let theme = context.theme
        let bar = Rect(0, canvas.height - footerHeight, canvas.width, footerHeight)
        let content = frame(canvas, context, "footer", bar, tone: .accent) ?? {
            canvas.fill(bar, theme.panel)
            canvas.fill(Rect(0, bar.y, bar.w, 1), theme.edge)
            return bar.inset(dx: 8, dy: 2)
        }()
        let font = context.fonts.tiny
        let y = content.midY - font.lineHeight / 2 + 1
        canvas.text(hint.uppercased(), at: Point(content.x, y), font: font, theme.textDim, maxWidth: content.w)
        if let trailing {
            canvas.text(trailing.uppercased(), at: Point(content.maxX, y), font: font, theme.accent, align: .right)
        }
        return Rect(0, 0, canvas.width, bar.y)
    }

    /// A segmented control. Returns each segment's rect for hit-testing.
    /// Keep `rect` at least 44 px tall when the tabs are tapped often.
    @discardableResult
    public static func tabs(_ canvas: Canvas, _ context: RenderContext, _ rect: Rect, labels: [String], selected: Int, tone: Tone = .accent) -> [Rect] {
        guard !labels.isEmpty else { return [] }
        let theme = context.theme
        let gap = 2
        let width = (rect.w - gap * (labels.count - 1)) / labels.count
        var rects: [Rect] = []
        for (i, label) in labels.enumerated() {
            let x = rect.x + i * (width + gap)
            let segment = Rect(x, rect.y, i == labels.count - 1 ? rect.maxX - x : width, rect.h)
            rects.append(segment)
            let on = i == selected
            if frame(canvas, context, on ? "tab-on" : "tab", segment, tone: on ? tone : .dim) == nil {
                canvas.fill(segment, on ? tone.color(theme).faded(0.25) : theme.panel)
                canvas.fill(Rect(segment.x, segment.maxY - 2, segment.w, 2), on ? tone.color(theme) : theme.edge)
            }
            let font = context.fonts.labelBold
            canvas.text(label.uppercased(), at: Point(segment.midX, segment.midY - font.lineHeight / 2 - 1), font: font,
                        on ? theme.text : theme.textDim, align: .center, maxWidth: segment.w - 6)
        }
        return rects
    }

    // MARK: Readouts

    /// Numeral sizes for `readout`: 24, 36, 56 and 80 px faces.
    public enum NumeralSize: Sendable {
        case small, medium, large, huge
    }

    /// A big numeral with a small unit and caption, e.g. "4.20" "$/H" "BURN".
    /// For `.large` and `.huge`, `value` must use digits and `:.%$-+/` only
    /// (the numeral faces' character set).
    /// `point` is the top-left (or top-right with `align: .right`).
    /// - Returns: the rect it covered.
    @discardableResult
    public static func readout(
        _ canvas: Canvas, _ context: RenderContext, at point: Point, value: String,
        unit: String? = nil, label: String? = nil, tone: Tone = .accent, size: NumeralSize = .large, align: TextAlign = .left
    ) -> Rect {
        let fonts = context.fonts
        let theme = context.theme
        let font: Font
        switch size {
        case .small: font = fonts.display
        case .medium: font = fonts.displayLarge
        case .large: font = fonts.numeral
        case .huge: font = fonts.numeralHuge
        }
        let unitFont = fonts.labelBold
        let valueWidth = font.width(of: value)
        let unitWidth = unit.map { unitFont.width(of: $0.uppercased()) + 3 } ?? 0
        let total = valueWidth + unitWidth
        let x = align == .right ? point.x - total : (align == .center ? point.x - total / 2 : point.x)
        var y = point.y
        if let label {
            canvas.text(label.uppercased(), at: Point(x + 1, y), font: fonts.tiny, theme.textDim)
            y += 10
        }
        canvas.text(value, at: Point(x, y), font: font, tone.color(theme))
        if let unit {
            canvas.text(unit.uppercased(), at: Point(x + valueWidth + 3, y + font.ascent - unitFont.ascent), font: unitFont, theme.textDim)
        }
        return Rect(x, point.y, total, y - point.y + font.lineHeight)
    }

    // MARK: Brand

    /// The GLANCE wordmark, fitted into `rect` (keeps its aspect ratio, centred).
    public static func wordmark(_ canvas: Canvas, _ context: RenderContext, _ rect: Rect, tone: Tone = .accent) {
        guard let image = art(context, "wordmark") else {
            let font = context.fonts.displayLarge
            canvas.text("GLANCE", at: Point(rect.midX, rect.midY - font.lineHeight / 2), font: font, tone.color(context.theme), align: .center)
            return
        }
        canvas.draw(image, in: fitted(image, in: rect), ramp: ramp(tone, context.theme))
    }

    /// The Glance emblem (an eye with an aperture iris), fitted into `rect`.
    public static func emblem(_ canvas: Canvas, _ context: RenderContext, _ rect: Rect, tone: Tone = .accent) {
        let size = min(rect.w, rect.h)
        let source = size > 56 ? "emblem-96" : "emblem-48"
        guard let image = art(context, source) else {
            canvas.strokeChamfered(rect.inset(2), cut: size / 4, tone.color(context.theme), width: 2)
            canvas.fillCircle(center: Point(rect.midX, rect.midY), radius: Double(size) / 6, tone.color(context.theme))
            return
        }
        canvas.draw(image, in: fitted(image, in: rect), ramp: ramp(tone, context.theme))
    }

    /// Full-screen painted frame around the edges (corner brackets and rails),
    /// for boot, idle and other full-bleed pages. Draw it over a cleared screen.
    public static func backplate(_ canvas: Canvas, _ context: RenderContext, idle: Bool = false, tone: Tone = .accent) {
        _ = frame(canvas, context, idle ? "backplate-idle" : "backplate", canvas.bounds, tone: tone)
    }

    /// The largest rect with `image`'s aspect ratio that fits in `rect`, centred.
    static func fitted(_ image: Bitmap, in rect: Rect) -> Rect {
        let scale = min(Double(rect.w) / Double(image.width), Double(rect.h) / Double(image.height))
        let w = Int((Double(image.width) * scale).rounded()), h = Int((Double(image.height) * scale).rounded())
        return Rect(rect.midX - w / 2, rect.midY - h / 2, w, h)
    }
}
