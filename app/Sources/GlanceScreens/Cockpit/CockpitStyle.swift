import Foundation
import GlanceCockpit
import GlanceCore

// Cockpit-specific widgets built on the public HUD kit: session rows, the
// action bar, a scroll hint, a terminal tail. Colours always come from the
// theme through HUD tones.

enum CockpitStyle {
    // MARK: Status

    static func tone(_ status: SessionStatus) -> HUD.Tone {
        switch status {
        case .needsYou: return .warn
        case .running: return .accent
        case .retrying: return .accent2
        case .failed: return .danger
        case .done: return .ok
        case .idle: return .dim
        }
    }

    static func icon(_ status: SessionStatus) -> String {
        switch status {
        case .needsYou: return "needs-you"
        case .running: return "running"
        case .retrying: return "retrying"
        case .failed: return "failed"
        case .done: return "done"
        case .idle: return "idle"
        }
    }

    /// The icon for what the session is doing right now.
    static func activityIcon(_ session: CockpitSession) -> String {
        if session.status == .needsYou { return "needs-you" }
        guard session.isRunning else { return icon(session.status) }
        if session.retry != nil { return "retrying" }
        switch session.phase {
        case .thinking: return "think"
        case .writing: return "edit"
        case .compacting: return "memory"
        case .tool: return toolIcon(session.tool?.name ?? "")
        case .starting, .idle: return session.tool.map { toolIcon($0.name) } ?? "running"
        }
    }

    static func toolIcon(_ tool: String) -> String {
        switch tool {
        case "shell", "bash", "exec_command", "write_stdin": return "shell"
        case "edit", "write", "patch", "multiedit", "apply_patch", "notebookedit": return "edit"
        case "read": return "read"
        case "grep", "glob", "list", "search": return "search"
        case "webfetch", "websearch", "fetch": return "web"
        case "subagent", "task", "agent", "spawn_agent": return "task"
        case "question": return "needs-you"
        default: return "bolt"
        }
    }

    static func permissionIcon(_ action: String) -> String {
        toolIcon(action) == "bolt" ? "lock" : toolIcon(action)
    }

    /// The portrait id for a session; children share nothing with parents on
    /// purpose, so a subagent has its own face.
    static func faceID(_ ref: SessionRef) -> String { ref.description }

    // MARK: Text

    /// `0:42`, `12:04`, `1:02:03`.
    static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// `now`, `5m`, `3h`, `2d`.
    static func age(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        switch s {
        case ..<60: return "now"
        case ..<3600: return "\(s / 60)m"
        case ..<86400: return "\(s / 3600)h"
        default: return "\(s / 86400)d"
        }
    }

    /// `12.3`, `140`, `0.4`: compact rate.
    static func rate(_ value: Double) -> String {
        if value < 10 { return String(format: "%.1f", value) }
        return String(Int(value.rounded()))
    }

    static func hostName(_ state: CockpitState, _ id: String) -> String {
        state.host(id)?.name ?? id
    }

    /// Spend for the row: dollars when the agent reports them, else tokens.
    static func spend(_ session: CockpitSession) -> String {
        if session.capabilities.contains(.reportsCost) || session.cost > 0 { return Format.cost(session.cost) }
        let tokens = session.tokens.total
        return tokens > 0 ? Format.tokens(tokens) + " tok" : "—"
    }

    /// Where it runs, for one line: project, and the machine when that is
    /// not this one.
    static func place(_ session: CockpitSession, _ state: CockpitState) -> String {
        var meta = session.projectName
        if let machine = session.machine {
            meta += " @ " + machine.lowercased()
        } else if state.host(session.host)?.isLocal != true {
            meta += " @ " + hostName(state, session.host).lowercased()
        }
        if let app = appTag(session) { meta += " · " + app.lowercased() }
        return meta
    }

    /// The short name of the app an agent runs inside (`T3` for T3 Code),
    /// for lines with little room. Nil in a plain terminal.
    static func appTag(_ session: CockpitSession) -> String? {
        guard let via = session.via else { return nil }
        return via == T3Reducer.appName ? "T3" : via
    }

    /// A small plate on the bottom edge of a portrait naming the agent
    /// (`CLAUDE`, `CODEX`, `OPENCODE`), so mixed lists stay readable.
    static func agentPlate(_ canvas: Canvas, _ context: RenderContext, face: Rect, kind: AgentKind) {
        let theme = context.theme
        let font = context.fonts.tiny
        let text = kind.tag
        let w = font.width(of: text) + 4
        let plate = Rect(face.midX - w / 2, face.maxY - 8, w, 9)
        canvas.fill(plate, theme.background)
        canvas.fill(Rect(plate.x, plate.y, plate.w, 1), kindTone(kind).color(theme).faded(0.8))
        canvas.text(text, at: Point(plate.x + 2, plate.y + 1), font: font, kindTone(kind).color(theme))
    }

    /// A steady colour per agent kind (theme roles, so every theme works).
    static func kindTone(_ kind: AgentKind) -> HUD.Tone {
        switch kind {
        case .openCode: return .accent
        case .claude: return .warn
        case .codex: return .ok
        default: return .accent2
        }
    }

    /// Up to `maxLines` wrapped lines; the last one ends in an ellipsis when
    /// text was cut.
    static func wrap(_ text: String, font: Font, width: Int, maxLines: Int) -> [String] {
        var lines = font.wrap(text, width: width)
        if lines.count > maxLines {
            lines = Array(lines.prefix(maxLines))
            lines[maxLines - 1] = font.truncated(lines[maxLines - 1] + "…", toWidth: width)
        }
        return lines
    }

    /// Keeps the head and tail of a long single-line value, e.g. a path:
    /// `app/Sources/…/Reset.swift`.
    static func middleTruncated(_ text: String, font: Font, width: Int) -> String {
        guard font.width(of: text) > width else { return text }
        let chars = Array(text)
        let ellipsis = font.has("…") ? "…" : "..."
        var keep = chars.count - 1
        while keep > 2 {
            let candidate = String(chars.prefix(keep / 2)) + ellipsis + String(chars.suffix(keep - keep / 2))
            if font.width(of: candidate) <= width { return candidate }
            keep -= 1
        }
        return font.truncated(text, toWidth: width)
    }

    // MARK: Session row

    /// Height of an overview row: three lines of text next to a portrait.
    static let rowHeight = 50

    /// A session row: portrait, title and cost, status chip with project and
    /// time, and what it is doing now. Running rows have a scan light sweeping
    /// along their bottom edge; rows that need you are lit and pulse.
    static func sessionRow(
        _ canvas: Canvas, _ context: RenderContext, _ rect: Rect, session: CockpitSession,
        state: CockpitState, children: Int, pressed: Bool, showFace: Bool = true
    ) {
        let theme = context.theme
        let fonts = context.fonts
        let status = session.status
        let tone = tone(status)
        let lit = status == .needsYou || pressed
        var content = HUD.frame(canvas, context, "row", rect, tone: lit ? (pressed ? .accent : tone) : .accent)
            ?? rect.inset(dx: 10, dy: 4)
        if lit {
            let level = pressed ? 1 : 0.35 + 0.45 * context.pulse(period: 1.4)
            _ = HUD.frame(canvas, context, "row", rect, tone: pressed ? .accent : tone, opacity: level)
        }
        // Status rail at the left edge, inside the frame's well.
        canvas.fill(Rect(rect.x + 4, rect.y + 9, 2, rect.h - 18), tone.color(theme).faded(status == .idle ? 0.5 : 1))

        if showFace {
            let side = 40
            let face = Rect(content.x - 3, rect.midY - side / 2, side, side)
            HUD.avatar(canvas, context, id: faceID(session.ref), face)
            let plated = state.showsAgentKinds
            if plated { agentPlate(canvas, context, face: face, kind: session.kind) }
            if status.isActive {
                // A little live light on the portrait's bezel (above the plate).
                HUD.dot(canvas, context, center: Point(face.maxX - 5, plated ? face.y + 5 : face.maxY - 5), tone: tone, pulsing: true)
            }
            _ = content.sliceLeft(side + 2)
        } else {
            let box = content.sliceLeft(26)
            HUD.icon(canvas, context, icon(status), center: Point(box.midX, box.midY), size: 24, tone: tone)
            _ = content.sliceLeft(2)
        }

        let top = content.y - 1
        // Line 1: title, cost on the right.
        let cost = spend(session)
        let costWidth = fonts.labelBold.width(of: cost)
        canvas.text(cost, at: Point(content.maxX, top), font: fonts.labelBold, lit ? tone.color(theme) : theme.text, align: .right)
        canvas.text(session.displayTitle, at: Point(content.x, top), font: fonts.labelBold, theme.text, maxWidth: content.w - costWidth - 6)

        // Line 2: status chip, project and host, time on the right.
        let y2 = top + 17
        let chipLevel = status == .needsYou ? 0.55 + 0.45 * context.pulse(period: 1.4) : 1
        let chipRect = Rect(content.x, y2, fonts.tiny.width(of: status.label) + 8, 12)
        if HUD.frame(canvas, context, "chip", chipRect, tone: tone, opacity: chipLevel) == nil {
            canvas.fillChamfered(chipRect, cut: 3, tone.color(theme).faded(chipLevel))
        }
        canvas.text(status.label, at: Point(chipRect.x + 4, y2 + 2), font: fonts.tiny, theme.background)
        var meta = place(session, state)
        if children > 0 { meta += " +\(children) sub" }
        let timeText: String
        if let run = session.runDuration(at: state.now) {
            timeText = clock(run)
        } else if status == .needsYou, let since = (session.permissions.map(\.askedAt) + session.questions.map(\.askedAt)).min() {
            timeText = clock(state.now.timeIntervalSince(since))
        } else {
            timeText = age(state.now.timeIntervalSince(session.updatedAt))
        }
        let timeWidth = fonts.small.width(of: timeText)
        canvas.text(timeText, at: Point(content.maxX, y2), font: fonts.small, theme.textDim, align: .right)
        canvas.text(meta, at: Point(chipRect.maxX + 5, y2), font: fonts.small, theme.textDim, maxWidth: content.maxX - chipRect.maxX - timeWidth - 12)

        // Line 3: what it is doing now.
        let y3 = top + 31
        let activityTone: HUD.Tone = status == .idle || status == .done ? .dim : tone
        canvas.text(session.activityLine, at: Point(content.x, y3), font: fonts.small, activityTone.color(theme), maxWidth: content.w)

        if status.isActive {
            // Scan light: a short bright dash sweeping along the bottom rail.
            let rail = Rect(rect.x + 14, rect.maxY - 3, rect.w - 28, 1)
            let period = 1.6
            let phase = (context.time / period).truncatingRemainder(dividingBy: 1)
            let dash = 28
            let x = rail.x + Int(Double(rail.w + dash) * phase) - dash
            canvas.withClip(rail) {
                canvas.fill(Rect(x, rail.y, dash, 1), tone.color(theme))
            }
        }
    }

    // MARK: Action bar

    /// One button in an action bar.
    struct BarButton {
        var id: String
        var label: String
        var tone: HUD.Tone = .accent
        var enabled = true
        /// Draw an icon instead of a label (narrow back buttons).
        var icon: String?
        /// Fixed width; nil shares the remaining space.
        var width: Int?
    }

    /// Lays out and draws a row of buttons. Returns each button's rect by id
    /// for hit-testing (disabled buttons are left out).
    @discardableResult
    static func actionBar(_ canvas: Canvas, _ context: RenderContext, _ rect: Rect, _ buttons: [BarButton], pressed: Point?) -> [String: Rect] {
        guard !buttons.isEmpty else { return [:] }
        let gap = 4
        let fixed = buttons.compactMap(\.width).reduce(0, +)
        let flexible = buttons.filter { $0.width == nil }.count
        let free = rect.w - fixed - gap * (buttons.count - 1)
        var x = rect.x
        var rects: [String: Rect] = [:]
        for (i, button) in buttons.enumerated() {
            var w = button.width ?? (flexible > 0 ? free / flexible : 0)
            if i == buttons.count - 1 { w = rect.maxX - x }
            let r = Rect(x, rect.y, w, rect.h)
            let down = button.enabled && (pressed.map(r.contains) ?? false)
            HUD.button(canvas, context, r, label: button.icon == nil ? button.label : "", tone: button.tone, pressed: down, enabled: button.enabled)
            if let icon = button.icon {
                HUD.icon(canvas, context, icon, center: Point(r.midX, r.midY), size: 24,
                         tone: down ? .dim : (button.enabled ? button.tone : .dim))
            }
            if button.enabled { rects[button.id] = r }
            x += w + gap
        }
        return rects
    }

    /// The standard bottom action bar position on a cockpit pane.
    static let barRect = Rect(4, 190, 312, 46)

    // MARK: Scroll hint

    /// A thin track with a thumb at the right edge of a list.
    static func scrollbar(_ canvas: Canvas, _ context: RenderContext, _ rect: Rect, offset: Int, visible: Int, total: Int) {
        guard total > visible, rect.h > 8 else { return }
        let theme = context.theme
        canvas.fill(Rect(rect.midX, rect.y, 1, rect.h), theme.edge)
        let thumbH = max(10, rect.h * visible / total)
        let maxOffset = max(1, total - visible)
        let thumbY = rect.y + (rect.h - thumbH) * min(offset, maxOffset) / maxOffset
        canvas.fill(Rect(rect.x, thumbY, rect.w, thumbH), theme.accent)
    }

    // MARK: Terminal tail

    /// The last lines of a session's transcript, newest at the bottom, in a
    /// terminal-style font. A block cursor blinks after the last line while
    /// the session runs.
    static func terminal(_ canvas: Canvas, _ context: RenderContext, _ rect: Rect, session: CockpitSession) {
        let theme = context.theme
        let font = context.fonts.small
        let lineHeight = font.lineHeight
        let capacity = max(1, rect.h / lineHeight)
        var rows: [(String, Color)] = []
        let source = session.transcript.isEmpty
            ? (session.textTail.isEmpty ? [] : [TranscriptLine(id: "tail", kind: .text, text: session.textTail, at: session.updatedAt)])
            : session.transcript
        // Walk back from the newest line until the window is full.
        for line in source.reversed() {
            let (prefix, color) = style(line.kind, theme)
            let text = line.text.replacingOccurrences(of: "\n", with: " ")
            var wrapped = font.wrap(prefix + text, width: rect.w - 2)
            // Tool lines stay one line; prose shows its newest lines.
            if line.kind != .text && line.kind != .reasoning, wrapped.count > 1 {
                wrapped = [font.truncated(prefix + text, toWidth: rect.w - 2)]
            }
            for piece in wrapped.reversed() {
                rows.insert((piece, color), at: 0)
                if rows.count >= capacity { break }
            }
            if rows.count >= capacity { break }
        }
        if rows.isEmpty {
            canvas.text("no output yet", at: Point(rect.x, rect.y), font: font, theme.textDim)
            return
        }
        canvas.withClip(rect) {
            for (i, row) in rows.enumerated() {
                canvas.text(row.0, at: Point(rect.x, rect.y + i * lineHeight), font: font, row.1)
            }
            if session.isRunning, Int(context.time * 2) % 2 == 0, let last = rows.last {
                let x = rect.x + font.width(of: last.0) + 2
                let y = rect.y + (rows.count - 1) * lineHeight
                if x + 6 <= rect.maxX {
                    canvas.fill(Rect(x, y + 1, 5, lineHeight - 3), theme.accent)
                } else if rows.count < capacity {
                    canvas.fill(Rect(rect.x, y + lineHeight + 1, 5, lineHeight - 3), theme.accent)
                }
            }
        }
    }

    private static func style(_ kind: TranscriptLine.Kind, _ theme: Theme) -> (String, Color) {
        switch kind {
        case .user: return ("> ", theme.accent2)
        case .text: return ("", theme.text)
        case .reasoning: return ("~ ", theme.textDim)
        case .tool: return ("$ ", theme.accent)
        case .toolDone: return ("$ ", theme.textDim)
        case .toolFailed: return ("x ", theme.danger)
        case .error: return ("! ", theme.danger)
        case .note: return ("# ", theme.textDim)
        }
    }

    // MARK: Small pieces

    /// A tiny caption over a value, sized for side columns.
    static func figure(_ canvas: Canvas, _ context: RenderContext, at point: Point, label: String, value: String, tone: HUD.Tone = .accent, width: Int) {
        canvas.text(label.uppercased(), at: point, font: context.fonts.tiny, context.theme.textDim)
        canvas.text(value, at: Point(point.x, point.y + 8), font: context.fonts.labelBold, tone.color(context.theme), maxWidth: width)
    }

    /// A status chip; returns its width.
    @discardableResult
    static func chip(_ canvas: Canvas, _ context: RenderContext, at point: Point, text: String, tone: HUD.Tone, level: Double = 1) -> Int {
        let fonts = context.fonts
        let rect = Rect(point.x, point.y, fonts.tiny.width(of: text.uppercased()) + 8, 12)
        if HUD.frame(canvas, context, "chip", rect, tone: tone, opacity: level) == nil {
            canvas.fillChamfered(rect, cut: 3, tone.color(context.theme).faded(level))
        }
        canvas.text(text.uppercased(), at: Point(rect.x + 4, rect.y + 2), font: fonts.tiny, context.theme.background)
        return rect.w
    }
}
