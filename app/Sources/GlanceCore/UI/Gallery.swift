import Foundation

/// Every screen with sample data, for the simulator, screenshots and tests.
/// A screen that is not listed here cannot be rendered by `glance-sim`.
public enum Gallery {
    public struct Entry {
        public var id: String
        public var summary: String
        public var make: () -> Screen

        public init(_ id: String, _ summary: String, _ make: @escaping () -> Screen) {
            self.id = id
            self.summary = summary
            self.make = make
        }
    }

    /// Each feature area adds its own static list in its own file and is
    /// concatenated here, so areas do not edit each other's entries.
    public static var all: [Entry] {
        kitEntries
    }

    public static func entry(_ id: String) -> Entry? {
        all.first { $0.id == id }
    }

    static let kitEntries: [Entry] = [
        Entry("kit", "HUD kit sampler: panels, bars, gauge, readout, badges, buttons") { KitDemoScreen() },
        Entry("kit-rows", "HUD kit: tabs, list rows with icons and avatars, toast, footer") { KitRowsScreen() },
        Entry("kit-sheet", "HUD kit: modal sheet over a page, pressed button") { KitSheetScreen() },
        Entry("kit-icons", "Every icon at 24 and 16 px") { KitIconsScreen() },
        Entry("kit-avatars", "The eight agent portraits at 48 and 96 px") { KitAvatarsScreen() },
        Entry("kit-brand", "Wordmark, emblem and the idle backplate") { KitBrandScreen() },
        Entry("kit-cockpit", "Example agent cockpit page built only from the kit") { KitCockpitScreen() },
    ]
}

/// Shows each basic HUD widget once. The reference page for the shared look.
final class KitDemoScreen: Screen {
    let id = "kit"
    let title = "KIT"
    let framesPerSecond = 10
    private var pressed: Point?

    func setPressed(_ point: Point?) { pressed = point }

    func draw(_ canvas: Canvas, _ context: RenderContext) {
        let fonts = context.fonts
        let theme = context.theme
        HUD.background(canvas, context)
        var area = HUD.header(canvas, context, title: "Glance kit", trailing: "v1").inset(dx: 6, dy: 5)

        var top = area.sliceTop(104)
        let left = HUD.panel(canvas, context, top.sliceLeft(152), title: "panel", highlighted: true)
        canvas.text("Body 8x16 text", at: Point(left.x, left.y), font: fonts.body, theme.text)
        canvas.text("small 6x12 · dim", at: Point(left.x, left.y + 16), font: fonts.small, theme.textDim)
        HUD.bar(canvas, context, Rect(left.x, left.y + 30, left.w, 10), value: 0.62)
        HUD.sparkline(
            canvas, context, Rect(left.x, left.y + 44, left.w, left.h - 44),
            values: (0..<40).map { 0.5 + 0.4 * sin(Double($0) / 4 + context.time) + 0.1 * sin(Double($0) * 1.7) }, tone: .accent2
        )

        _ = top.sliceLeft(6)
        let right = HUD.panel(canvas, context, top, title: "gauge", tone: .accent2)
        let center = Point(right.x + 30, right.y + 38)
        HUD.gauge(canvas, context, center: center, radius: 24, value: 0.72, tone: .accent2)
        canvas.text("72", at: Point(center.x, center.y - 9), font: fonts.titleLarge, theme.text, align: .center)
        HUD.readout(canvas, context, at: Point(right.maxX - 2, right.y), value: "4.20", label: "burn $/h", tone: .warn, size: .small, align: .right)
        HUD.dot(canvas, context, center: Point(right.x + 72, right.maxY - 20), tone: .ok, pulsing: true)
        canvas.text("live", at: Point(right.x + 81, right.maxY - 26), font: fonts.small, theme.text)
        HUD.badge(canvas, context, at: Point(right.x + 66, right.maxY - 12), text: "needs you", tone: .warn)

        _ = area.sliceTop(4)
        var buttons = area.sliceBottom(46)
        let clock = area
        canvas.text("12:48", at: Point(clock.x + 2, clock.y), font: fonts.displayLarge, theme.accent)
        canvas.text("Display · Orbitron", at: Point(clock.x + 150, clock.y + 4), font: fonts.label, theme.text)
        canvas.text("Label · Chakra Petch", at: Point(clock.x + 150, clock.y + 21), font: fonts.labelSmall, theme.textDim)

        let allow = buttons.sliceLeft((buttons.w - 6) / 2)
        _ = buttons.sliceLeft(6)
        HUD.button(canvas, context, allow, label: "Allow", tone: .ok, pressed: pressed.map(allow.contains) ?? false)
        HUD.button(canvas, context, buttons, label: "Deny", tone: .danger, pressed: pressed.map(buttons.contains) ?? false)
    }
}

/// Tabs, list rows (icon, avatar, highlighted), a toast and the footer.
final class KitRowsScreen: Screen {
    let id = "kit-rows"
    let title = "ROWS"

    func draw(_ canvas: Canvas, _ context: RenderContext) {
        HUD.background(canvas, context)
        var area = HUD.header(canvas, context, title: "Sessions", trailing: "4 live")
        area = HUD.footer(canvas, context, hint: "tap a row · hold to stop", trailing: "$4.20/h")
        area.y = 22
        area.h -= 22
        area = area.inset(dx: 6, dy: 4)
        HUD.tabs(canvas, context, area.sliceTop(30), labels: ["All", "Busy", "Done"], selected: 0)
        _ = area.sliceTop(4)
        let rows: [(String, String, HUD.Leading, String, HUD.Tone, Bool)] = [
            ("Forge", "editing HUD.swift", .avatar("forge"), "$0.42", .accent, false),
            ("Pixel", "waiting for you", .avatar("pixel"), "$0.08", .warn, true),
            ("Shell", "swift build", .icon("shell"), "12s", .accent2, false),
        ]
        for row in rows {
            HUD.row(canvas, context, area.sliceTop(40), title: row.0, subtitle: row.1, leading: row.2, trailing: row.3, tone: row.4, highlighted: row.5)
            _ = area.sliceTop(3)
        }
        HUD.toast(canvas, context, area.sliceBottom(30), text: "Nova finished: 14 files", icon: "done", tone: .ok)
    }
}

/// A modal sheet asking for permission, over a dimmed list.
final class KitSheetScreen: Screen {
    let id = "kit-sheet"
    let title = "SHEET"

    func draw(_ canvas: Canvas, _ context: RenderContext) {
        let theme = context.theme
        HUD.background(canvas, context)
        var area = HUD.header(canvas, context, title: "Cockpit", trailing: "12:48").inset(dx: 6, dy: 5)
        for i in 0..<4 {
            HUD.row(canvas, context, area.sliceTop(40), title: ["Forge", "Atlas", "Pixel", "Nova"][i], subtitle: "working", leading: .avatar(["forge", "atlas-7", "pixel", "nova"][i]), trailing: "$0.42")
            _ = area.sliceTop(3)
        }
        var body = HUD.sheet(canvas, context, Rect(16, 30, 288, 200), title: "Allow shell?", tone: .warn)
        HUD.avatar(canvas, context, id: "pixel", Rect(body.x, body.y, 48, 48))
        canvas.paragraph("Pixel wants to run:", in: Rect(body.x + 56, body.y + 2, body.w - 56, 14), font: context.fonts.small, theme.textDim)
        canvas.text("rm -rf .build", at: Point(body.x + 56, body.y + 18), font: context.fonts.body, theme.text, maxWidth: body.w - 56)
        HUD.badge(canvas, context, at: Point(body.x + 56, body.y + 38), text: "shell", tone: .accent2)
        var buttons = body.sliceBottom(46)
        let allow = buttons.sliceLeft((buttons.w - 6) / 2)
        _ = buttons.sliceLeft(6)
        HUD.button(canvas, context, allow, label: "Allow", tone: .ok, pressed: true)
        HUD.button(canvas, context, buttons, label: "Deny", tone: .danger)
    }
}

/// The eight portraits at 48 px, and two at 96 px.
final class KitAvatarsScreen: Screen {
    let id = "kit-avatars"
    let title = "AVATARS"
    /// Ids that hash to portraits 1...8 in order, so the page shows each once.
    static let ids: [String] = {
        var found = [String?](repeating: nil, count: HUD.avatarCount)
        var n = 0
        while found.contains(where: { $0 == nil }) {
            let id = "agent-\(n)"
            let i = HUD.avatarIndex(for: id)
            if found[i] == nil { found[i] = id }
            n += 1
        }
        return found.map { $0! }
    }()

    func draw(_ canvas: Canvas, _ context: RenderContext) {
        HUD.background(canvas, context)
        let area = HUD.header(canvas, context, title: "Agents", trailing: "48 / 96 px")
        let names = ["Forge", "Atlas", "Pixel", "Nova", "Hex", "Bolt", "Echo", "Ronin"]
        for i in 0..<8 {
            let x = area.x + 6 + (i % 4) * 54, y = area.y + 6 + (i / 4) * 66
            HUD.avatar(canvas, context, id: Self.ids[i], Rect(x, y, 48, 48))
            canvas.text(names[i].uppercased(), at: Point(x + 24, y + 50), font: context.fonts.tiny, context.theme.textDim, align: .center)
        }
        HUD.avatar(canvas, context, id: Self.ids[0], Rect(226, 28, 90, 90), tone: .accent)
        HUD.avatar(canvas, context, id: Self.ids[6], Rect(226, 124, 90, 90), tone: .warn)
        HUD.footer(canvas, context, hint: "HUD.avatar(id:) picks a stable face per session")
    }
}

/// Wordmark, emblem and the idle backplate, as on the boot screen.
final class KitBrandScreen: Screen {
    let id = "kit-brand"
    let title = "BRAND"

    func draw(_ canvas: Canvas, _ context: RenderContext) {
        canvas.clear(context.theme.background)
        HUD.backplate(canvas, context, idle: true, tone: .dim)
        HUD.emblem(canvas, context, Rect(124, 30, 72, 72))
        HUD.wordmark(canvas, context, Rect(40, 110, 240, 48))
        canvas.text("AGENT COCKPIT · v0.0.1", at: Point(160, 168), font: context.fonts.small, context.theme.textDim, align: .center)
        HUD.bar(canvas, context, Rect(80, 190, 160, 10), value: 0.4 + 0.3 * context.pulse(period: 3))
    }
}

/// An agent cockpit page built from kit parts only, as the mockups intend.
final class KitCockpitScreen: Screen {
    let id = "kit-cockpit"
    let title = "COCKPIT"

    func draw(_ canvas: Canvas, _ context: RenderContext) {
        let theme = context.theme
        HUD.background(canvas, context)
        var area = HUD.header(canvas, context, title: "Cockpit", trailing: "12:48").inset(dx: 5, dy: 4)
        var buttons = area.sliceBottom(46)
        _ = area.sliceBottom(4)
        let side = area.sliceRight(100)
        _ = area.sliceRight(4)
        let rows: [(String, String, String, String, HUD.Tone, Bool)] = [
            ("Forge", "editing HUD.swift", "forge", "$0.42", .accent, false),
            ("Atlas", "running tests", "atlas-7", "$1.10", .accent, false),
            ("Pixel", "waiting for you", "pixel", "$0.08", .warn, true),
        ]
        let height = (area.h - 4) / 3
        for (i, row) in rows.enumerated() {
            HUD.row(canvas, context, area.sliceTop(height), title: row.0, subtitle: row.1, leading: .avatar(row.2), trailing: row.3, tone: row.4, highlighted: row.5)
            if i < 2 { _ = area.sliceTop(2) }
        }
        let panel = HUD.panel(canvas, context, side, title: "context")
        let center = Point(panel.midX, panel.y + 30)
        HUD.gauge(canvas, context, center: center, radius: 22, value: 0.72)
        canvas.text("72%", at: Point(center.x, center.y - 7), font: context.fonts.labelBold, theme.text, align: .center)
        HUD.readout(canvas, context, at: Point(panel.midX, panel.maxY - 40), value: "$4.20", tone: .warn, size: .small, align: .center)
        canvas.text("BURN/H", at: Point(panel.midX, panel.maxY - 8), font: context.fonts.tiny, theme.textDim, align: .center)
        let allow = buttons.sliceLeft((buttons.w - 6) / 2)
        _ = buttons.sliceLeft(6)
        HUD.button(canvas, context, allow, label: "Allow", tone: .ok)
        HUD.button(canvas, context, buttons, label: "Deny", tone: .danger)
    }
}

/// Every icon in the set, 24 px with its 16 px twin, tone by group.
final class KitIconsScreen: Screen {
    let id = "kit-icons"
    let title = "ICONS"

    func draw(_ canvas: Canvas, _ context: RenderContext) {
        HUD.background(canvas, context)
        let area = HUD.header(canvas, context, title: "Icons", trailing: "24 / 16 px")
        let columns = 6
        let cellW = area.w / columns, cellH = 34
        // The first 36 (agent, tool, action, system); the deck's are on `kit-icons-deck`.
        for (i, name) in HUD.iconNames.prefix(36).enumerated() {
            let x = area.x + (i % columns) * cellW + 4, y = area.y + 3 + (i / columns) * cellH
            let tone: HUD.Tone = i < 6 ? [.accent, .dim, .warn, .ok, .danger, .accent2][i] : (i < 13 ? .accent : (i < 20 ? .accent2 : .ok))
            HUD.icon(canvas, context, name, at: Point(x, y), size: 24, tone: tone)
            HUD.icon(canvas, context, name, at: Point(x + 28, y + 8), size: 16, tone: tone)
            canvas.text(name.uppercased(), at: Point(x, y + 25), font: context.fonts.tiny, context.theme.textDim, maxWidth: cellW - 4)
        }
    }
}
