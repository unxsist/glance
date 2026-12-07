import Foundation
import GlanceCockpit
import GlanceCore

/// The configured presets as big tiles. Tap one to see what it will do,
/// confirm to launch, then open the new session or stay.
final class LauncherPane: CockpitPane {
    enum Sheet: Equatable {
        /// Asking to confirm a launch.
        case confirm(Preset)
        /// The launch worked; offer to open it.
        case launched(Preset, SessionRef)
        case failed(Preset, String)
    }

    private(set) var page = 0
    private(set) var sheet: Sheet?
    /// The preset being launched right now.
    private(set) var launching: String?
    private(set) var tileHits: [(Rect, Preset)] = []
    private(set) var hits: [String: Rect] = [:]

    static let perPage = 4

    var presets: [Preset] { nav.config.current(at: nav.time).presets }

    var pageCount: Int { max(1, (presets.count + Self.perPage - 1) / Self.perPage) }

    override func framesPerSecond(_ state: CockpitState) -> Int { launching == nil ? 0 : 10 }

    override func draw(_ canvas: Canvas, _ context: RenderContext, _ state: CockpitState) {
        HUD.background(canvas, context)
        let all = presets
        HUD.header(canvas, context, title: "Launch", trailing: all.isEmpty ? nil : "\(all.count) presets")
        tileHits = []
        hits = [:]
        if all.isEmpty {
            empty(canvas, context)
        } else {
            grid(canvas, context, state, all)
        }
        if let sheet { drawSheet(canvas, context, state, sheet) }
    }

    private func grid(_ canvas: Canvas, _ context: RenderContext, _ state: CockpitState, _ all: [Preset]) {
        let theme = context.theme
        let fonts = context.fonts
        page = min(page, pageCount - 1)
        let scrolls = pageCount > 1
        let area = Rect(4, 25, scrolls ? 304 : 312, 196)
        let cellW = (area.w - 4) / 2, cellH = (area.h - 4) / 2
        for (slot, preset) in all.dropFirst(page * Self.perPage).prefix(Self.perPage).enumerated() {
            let cell = Rect(area.x + (slot % 2) * (cellW + 4), area.y + (slot / 2) * (cellH + 4), cellW, cellH)
            let host = state.host(preset.host)
            let reachable = host?.connection.isLive ?? false
            let busy = launching == preset.name
            let down = sheet == nil && isPressed(cell)
            let tone: HUD.Tone = busy ? .accent2 : (reachable ? .accent : .dim)
            var content = HUD.panel(canvas, context, cell, tone: tone, highlighted: busy || down)
            HUD.icon(canvas, context, "launch", at: Point(content.x, content.y + 1), size: 24, tone: reachable ? .accent2 : .dim)
            canvas.text(preset.name, at: Point(content.x + 30, content.y), font: fonts.labelBold, reachable ? theme.text : theme.textDim, maxWidth: content.w - 30)
            let hostLabel = (host?.name ?? preset.host).lowercased()
            canvas.text(hostLabel, at: Point(content.x + 30, content.y + 17), font: fonts.small, reachable ? theme.accent : theme.danger, maxWidth: content.w - 30)
            _ = content.sliceTop(32)
            let project = URL(fileURLWithPath: preset.directory).lastPathComponent
            let agent = [preset.agent, preset.modelRef?.id].compactMap { $0 }.joined(separator: " · ")
            canvas.text(project, at: Point(content.x, content.y), font: fonts.small, theme.text, maxWidth: content.w)
            canvas.text(agent.isEmpty ? "default agent" : agent, at: Point(content.x, content.y + 13), font: fonts.small, theme.textDim, maxWidth: content.w)
            if busy {
                // An indeterminate sweep while the server creates the session.
                let bar = Rect(content.x, content.maxY - 10, content.w, 10)
                let phase = (context.time / 1.2).truncatingRemainder(dividingBy: 1)
                HUD.bar(canvas, context, bar, value: 0, tone: .accent2, segments: 12)
                let seg = Int(phase * 12)
                canvas.withClip(bar.inset(2)) {
                    let w = bar.w / 12
                    canvas.fill(Rect(bar.x + 2 + seg * w, bar.y + 2, w * 3 - 1, bar.h - 4), theme.accent2)
                }
            } else if let prompt = preset.prompt, !prompt.isEmpty {
                canvas.text(prompt, at: Point(content.x, content.y + 27), font: fonts.tiny, theme.textDim, maxWidth: content.w)
            } else {
                canvas.text("STARTS IDLE", at: Point(content.x, content.y + 27), font: fonts.tiny, theme.textDim)
            }
            tileHits.append((cell, preset))
        }
        if scrolls {
            CockpitStyle.scrollbar(canvas, context, Rect(311, area.y + 2, 4, area.h - 4), offset: page, visible: 1, total: pageCount)
        }
    }

    private func empty(_ canvas: Canvas, _ context: RenderContext) {
        let theme = context.theme
        let fonts = context.fonts
        let panel = HUD.panel(canvas, context, Rect(4, 26, 312, 196), title: "no presets", tone: .dim)
        HUD.icon(canvas, context, "launch", at: Point(panel.x, panel.y + 2), size: 24, tone: .accent2)
        canvas.text("ONE-TOUCH AGENTS", at: Point(panel.x + 32, panel.y + 4), font: fonts.title, theme.text)
        canvas.paragraph(
            "Add presets to ~/.config/glance/presets.json and they show up here as tiles.",
            in: Rect(panel.x, panel.y + 32, panel.w, 26), font: fonts.small, theme.textDim)
        let example = [
            "{ \"presets\": [",
            "  { \"name\": \"Fix CI\",",
            "    \"directory\": \"/srv/app\",",
            "    \"host\": \"beast\", \"agent\": \"build\",",
            "    \"prompt\": \"CI is red. Fix it.\" } ] }",
        ]
        let box = Rect(panel.x, panel.y + 62, panel.w, example.count * 12 + 8)
        canvas.fill(box, theme.background)
        canvas.fill(Rect(box.x, box.y, 2, box.h), theme.accent2.faded(0.7))
        for (i, line) in example.enumerated() {
            canvas.text(line, at: Point(box.x + 8, box.y + 4 + i * 12), font: fonts.small, theme.accent, maxWidth: box.w - 10)
        }
        canvas.text("SEE DOCS/OPENCODE.MD", at: Point(panel.x, box.maxY + 8), font: fonts.tiny, theme.textDim)
    }

    // MARK: Sheets

    private func drawSheet(_ canvas: Canvas, _ context: RenderContext, _ state: CockpitState, _ sheet: Sheet) {
        let theme = context.theme
        let fonts = context.fonts
        switch sheet {
        case .confirm(let preset):
            var body = HUD.sheet(canvas, context, Rect(10, 26, 300, 206), title: "Launch \(preset.name)?", tone: .accent2)
            let host = CockpitStyle.hostName(state, preset.host)
            let rows: [(String, String)] = [
                ("where", "\(host.lowercased()) · \(preset.directory)"),
                ("agent", [preset.agent ?? "default", preset.model ?? "default model"].joined(separator: " · ")),
            ]
            var y = body.y
            for row in rows {
                canvas.text(row.0.uppercased(), at: Point(body.x, y + 2), font: fonts.tiny, theme.textDim)
                canvas.text(row.1, at: Point(body.x + 40, y), font: fonts.small, theme.text, maxWidth: body.w - 40)
                y += 14
            }
            let prompt = preset.prompt.flatMap { $0.isEmpty ? nil : $0 }
            canvas.text("PROMPT", at: Point(body.x, y + 2), font: fonts.tiny, theme.textDim)
            if let prompt {
                let lines = CockpitStyle.wrap(prompt, font: fonts.small, width: body.w - 40, maxLines: 3)
                for (i, line) in lines.enumerated() {
                    canvas.text(line, at: Point(body.x + 40, y + i * 12), font: fonts.small, theme.accent)
                }
            } else {
                canvas.text("none: the session starts idle", at: Point(body.x + 40, y), font: fonts.small, theme.textDim)
            }
            let bar = body.sliceBottom(46)
            hits = CockpitStyle.actionBar(canvas, context, bar, [
                .init(id: "cancel", label: "Cancel", tone: .dim),
                .init(id: "launch", label: "Launch", tone: .accent2),
            ], pressed: nav.pressed)
        case .launched(let preset, let ref):
            var body = HUD.sheet(canvas, context, Rect(10, 40, 300, 180), title: "Launched", tone: .ok)
            HUD.avatar(canvas, context, id: CockpitStyle.faceID(ref), Rect(body.x, body.y, 48, 48))
            canvas.text(preset.title ?? preset.name, at: Point(body.x + 56, body.y + 4), font: fonts.labelBold, theme.text, maxWidth: body.w - 56)
            let what = preset.prompt.flatMap { $0.isEmpty ? nil : "working on it now" } ?? "waiting for a prompt"
            canvas.text("\(CockpitStyle.hostName(state, ref.host).lowercased()) · \(what)", at: Point(body.x + 56, body.y + 24), font: fonts.small, theme.textDim, maxWidth: body.w - 56)
            let bar = body.sliceBottom(46)
            hits = CockpitStyle.actionBar(canvas, context, bar, [
                .init(id: "close", label: "Done", tone: .dim),
                .init(id: "open", label: "Open it", tone: .ok),
            ], pressed: nav.pressed)
        case .failed(let preset, let reason):
            var body = HUD.sheet(canvas, context, Rect(10, 40, 300, 180), title: "Launch failed", tone: .danger)
            HUD.icon(canvas, context, "failed", at: Point(body.x, body.y + 2), size: 24, tone: .danger)
            canvas.text(preset.name, at: Point(body.x + 32, body.y), font: fonts.labelBold, theme.text, maxWidth: body.w - 32)
            canvas.paragraph(reason, in: Rect(body.x + 32, body.y + 20, body.w - 32, 52), font: fonts.small, theme.danger, maxLines: 4)
            let bar = body.sliceBottom(46)
            hits = CockpitStyle.actionBar(canvas, context, bar, [
                .init(id: "close", label: "OK", tone: .dim),
                .init(id: "retry", label: "Try again", tone: .accent2),
            ], pressed: nav.pressed)
        }
    }

    // MARK: Input

    override func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        if let sheet {
            guard case .tap(let point) = gesture, let id = hits.first(where: { $0.value.contains(point) })?.key else { return false }
            switch (id, sheet) {
            case ("launch", .confirm(let preset)), ("retry", .failed(let preset, _)):
                self.sheet = nil
                launch(preset)
            case ("open", .launched(_, let ref)):
                self.sheet = nil
                nav.push(SessionDetailPane(nav: nav, ref: ref))
            default:
                self.sheet = nil
            }
            return true
        }
        switch gesture {
        case .tap(let point):
            guard launching == nil, let preset = tileHits.first(where: { $0.0.contains(point) })?.1 else { return false }
            sheet = .confirm(preset)
            return true
        case .swipe(.up, _) where page < pageCount - 1:
            page += 1
            return true
        case .swipe(.down, _) where page > 0:
            page -= 1
            return true
        default:
            return false
        }
    }

    /// Creates the session; the result comes back as a sheet.
    func launch(_ preset: Preset) {
        guard launching == nil else { return }
        launching = preset.name
        let store = nav.store
        let box = LaunchResult()
        // The tile shows progress itself; a banner would hide the tile.
        nav.actions.run(busy: nil, done: nil, {
            box.ref = try await store.launch(preset)
        }, onSuccess: { [weak self] in
            guard let self else { return }
            self.launching = nil
            if let ref = box.ref { self.sheet = .launched(preset, ref) }
        }, onFailure: { [weak self] error in
            guard let self else { return }
            self.launching = nil
            let reason = error.description
            self.sheet = .failed(preset, reason.prefix(1).uppercased() + reason.dropFirst() + ".")
        })
    }

    /// Gallery hook: show a state without running anything.
    func stage(sheet: Sheet?, launching: String? = nil) {
        self.sheet = sheet
        self.launching = launching
    }
}

/// Carries the new session's ref out of the detached launch task.
private final class LaunchResult: @unchecked Sendable {
    var ref: SessionRef?
}
