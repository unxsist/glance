import Foundation
import GlanceCockpit
import GlanceCore

/// Every top-level session, most urgent first, under a strip of fleet-wide
/// numbers. Tap a row to open it; swipe up and down to scroll.
final class OverviewPane: CockpitPane {
    /// Index of the first visible row.
    private(set) var offset = 0
    /// Rows drawn last frame, for hit-testing what the user actually saw.
    private(set) var rowHits: [(Rect, SessionRef)] = []
    private(set) var rowCount = 0

    static let visibleRows = 3
    static let listTop = 66

    override func framesPerSecond(_ state: CockpitState) -> Int {
        let rows = visibleSessions(state)
        if rows.contains(where: { $0.status.isActive }) { return 8 }
        if rows.contains(where: { $0.status == .needsYou }) { return 6 }
        return 0
    }

    private func roots(_ state: CockpitState) -> [CockpitSession] {
        state.rootSessions.map { state.rollup($0) }
    }

    private func visibleSessions(_ state: CockpitState) -> ArraySlice<CockpitSession> {
        let all = roots(state)
        let start = min(offset, max(0, all.count - Self.visibleRows))
        return all.dropFirst(start).prefix(Self.visibleRows)
    }

    var maxOffset: Int { max(0, rowCount - Self.visibleRows) }

    /// Scrolls by `rows` (positive is down the list), clamped.
    func scroll(by rows: Int) -> Bool {
        let target = max(0, min(maxOffset, offset + rows))
        guard target != offset else { return false }
        offset = target
        return true
    }

    override func refresh(_ state: CockpitState) {
        rowCount = state.rootSessions.count
        offset = min(offset, maxOffset)
    }

    override func draw(_ canvas: Canvas, _ context: RenderContext, _ state: CockpitState) {
        HUD.background(canvas, context)
        let total = state.rootSessions.count
        HUD.header(canvas, context, title: "Agents", trailing: total == 0 ? nil : "\(state.sessions.count) sessions")
        summary(canvas, context, state)
        rowHits = []
        if total == 0 {
            empty(canvas, context, state)
        } else {
            list(canvas, context, state)
        }
        footer(canvas, context, state, total: total)
    }

    // MARK: Summary strip

    private func summary(_ canvas: Canvas, _ context: RenderContext, _ state: CockpitState) {
        let theme = context.theme
        let fonts = context.fonts
        let strip = Rect(4, 24, 312, 40)
        // Flat instrument strip: a painted panel here costs ~3 KB per repaint
        // on a page that already carries three portraits.
        canvas.fill(strip.inset(dx: 0, dy: 2), theme.panel)
        canvas.fill(Rect(strip.x, strip.maxY - 3, strip.w, 1), theme.edge)
        let content = strip.inset(dx: 8, dy: 7)
        let cells = 4
        let width = content.w / cells
        let running = state.runningCount
        let waiting = state.attentionCount
        let burn = state.costPerHourNow
        let tokens = state.tokensPerSecondNow

        for i in 0..<cells {
            let cell = Rect(content.x + i * width, content.y - 2, width - 4, content.h + 3)
            if i > 0 { canvas.fill(Rect(cell.x - 3, cell.y + 3, 1, cell.h - 6), theme.edge) }
            switch i {
            case 0:
                HUD.icon(canvas, context, "running", center: Point(cell.x + 9, cell.midY), size: 16, tone: running > 0 ? .accent : .dim)
                cellText(canvas, context, cell.offset(20, 0), label: "running", value: "\(running)", tone: running > 0 ? .accent : .dim)
            case 1:
                let tone: HUD.Tone = waiting > 0 ? .warn : .dim
                if waiting > 0 {
                    HUD.dot(canvas, context, center: Point(cell.x + 8, cell.midY), tone: .warn, pulsing: true)
                } else {
                    HUD.icon(canvas, context, "done", center: Point(cell.x + 9, cell.midY), size: 16, tone: .dim)
                }
                cellText(canvas, context, cell.offset(20, 0), label: "need you", value: "\(waiting)", tone: tone)
            case 2:
                HUD.sparkline(canvas, context, Rect(cell.x, cell.y + 4, cell.w, cell.h - 4), values: state.costBurnPerHour, tone: .dim)
                cellText(canvas, context, cell.offset(2, 0), label: "burn /h", value: Format.cost(burn), tone: burn > 0 ? .warn : .dim)
            default:
                HUD.sparkline(canvas, context, Rect(cell.x, cell.y + 4, cell.w, cell.h - 4), values: state.tokensPerSecond, tone: .dim)
                cellText(canvas, context, cell.offset(2, 0), label: "tok/s", value: CockpitStyle.rate(tokens), tone: tokens > 0 ? .accent : .dim)
            }
        }
        _ = fonts
    }

    private func cellText(_ canvas: Canvas, _ context: RenderContext, _ cell: Rect, label: String, value: String, tone: HUD.Tone) {
        canvas.text(label.uppercased(), at: Point(cell.x, cell.y + 1), font: context.fonts.tiny, context.theme.textDim)
        canvas.text(value, at: Point(cell.x, cell.y + 9), font: context.fonts.labelBold, tone.color(context.theme))
    }

    // MARK: List

    private func list(_ canvas: Canvas, _ context: RenderContext, _ state: CockpitState) {
        let all = roots(state)
        offset = min(offset, max(0, all.count - Self.visibleRows))
        var y = Self.listTop
        let scrolls = all.count > Self.visibleRows
        let width = scrolls ? 304 : 312
        for session in all.dropFirst(offset).prefix(Self.visibleRows) {
            let rect = Rect(4, y, width, CockpitStyle.rowHeight)
            CockpitStyle.sessionRow(
                canvas, context, rect, session: session, state: state,
                children: state.children(of: session.ref).count, pressed: isPressed(rect))
            rowHits.append((rect, session.ref))
            y += CockpitStyle.rowHeight + 3
        }
        if scrolls {
            let track = Rect(311, Self.listTop + 2, 4, Self.visibleRows * (CockpitStyle.rowHeight + 3) - 7)
            CockpitStyle.scrollbar(canvas, context, track, offset: offset, visible: Self.visibleRows, total: all.count)
        }
    }

    private func empty(_ canvas: Canvas, _ context: RenderContext, _ state: CockpitState) {
        let theme = context.theme
        let fonts = context.fonts
        let area = Rect(4, 66, 312, 156)
        let panel = HUD.panel(canvas, context, area, title: "standing by", tone: .dim)
        HUD.emblem(canvas, context, Rect(panel.x + 4, panel.y + 6, 64, 64), tone: .dim)
        let text = Rect(panel.x + 80, panel.y + 4, panel.w - 84, panel.h)
        canvas.text("NO AGENTS YET", at: Point(text.x, text.y), font: fonts.title, theme.text, maxWidth: text.w)
        canvas.paragraph(
            "Launch one from the LAUNCH page, start opencode, or run claude or codex with Glance's hooks.",
            in: Rect(text.x, text.y + 22, text.w, 50), font: fonts.small, theme.textDim, maxLines: 4)
        // Which hosts are being watched, so an empty list is clearly not a
        // broken connection.
        var y = panel.y + 82
        canvas.text("WATCHING", at: Point(panel.x + 4, y), font: fonts.tiny, theme.textDim)
        y += 11
        var x = panel.x + 4
        for host in state.hosts.prefix(4) {
            let tone: HUD.Tone = host.connection.isLive ? .ok : (host.connection == .connecting ? .accent : .danger)
            HUD.dot(canvas, context, center: Point(x + 4, y + 6), tone: tone, pulsing: host.connection == .connecting)
            let label = host.name
            let w = canvas.text(label, at: Point(x + 12, y), font: fonts.small, theme.text, maxWidth: 120)
            x += w + 24
            if x > panel.maxX - 60 { x = panel.x + 4; y += 14 }
        }
        if state.hosts.isEmpty {
            canvas.text("no OpenCode server found", at: Point(panel.x + 4, y), font: fonts.small, theme.warn)
        }
    }

    private func footer(_ canvas: Canvas, _ context: RenderContext, _ state: CockpitState, total: Int) {
        let theme = context.theme
        let trouble = state.hosts.filter { host in
            switch host.connection {
            case .unreachable, .authFailed: return true
            default: return false
            }
        }
        var position: String?
        if total > Self.visibleRows {
            let first = offset + 1, last = min(total, offset + Self.visibleRows)
            position = "\(first)-\(last) of \(total)"
        }
        if trouble.isEmpty {
            HUD.footer(canvas, context, hint: total > Self.visibleRows ? "tap to open · swipe up/down" : (total > 0 ? "tap a session to open it" : ""), trailing: position)
            return
        }
        // Host trouble: present, in the warning colour, but only as fine print.
        HUD.footer(canvas, context, hint: "", trailing: position)
        let names = trouble.map { "\($0.name.uppercased()) \($0.connection.label)" }.joined(separator: " · ")
        let y = Display.height - HUD.footerHeight + 5
        HUD.icon(canvas, context, "network", at: Point(11, y - 4), size: 16, tone: .warn)
        canvas.text(names, at: Point(29, y), font: context.fonts.tiny, theme.warn.faded(0.85), maxWidth: position == nil ? 280 : 200)
    }

    // MARK: Input

    override func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        switch gesture {
        case .tap(let point):
            guard let hit = rowHits.first(where: { $0.0.contains(point) }) else { return false }
            if nav.openElsewhere?(hit.1) == true { return true }
            nav.push(SessionDetailPane(nav: nav, ref: hit.1))
            return true
        case .swipe(.up, _):
            return scroll(by: Self.visibleRows - 1)
        case .swipe(.down, _):
            return scroll(by: -(Self.visibleRows - 1))
        default:
            return false
        }
    }
}
