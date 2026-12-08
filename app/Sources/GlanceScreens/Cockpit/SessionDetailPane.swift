import Foundation
import GlanceCockpit
import GlanceCore

/// One session up close: who and where, what it is doing, the tail of its
/// output, throughput and spend, and what you can do about it.
final class SessionDetailPane: CockpitPane {
    let ref: SessionRef
    /// The stop confirmation is showing.
    private(set) var confirmingStop = false
    private(set) var hits: [String: Rect] = [:]

    init(nav: CockpitNavigator, ref: SessionRef) {
        self.ref = ref
        super.init(nav: nav)
    }

    override func framesPerSecond(_ state: CockpitState) -> Int {
        guard let session = state.session(ref) else { return 0 }
        if session.isRunning { return 8 }
        return session.needsYou ? 6 : 0
    }

    override func draw(_ canvas: Canvas, _ context: RenderContext, _ state: CockpitState) {
        HUD.background(canvas, context)
        hits = [:]
        guard let session = state.session(ref) else {
            HUD.header(canvas, context, title: "Session")
            let theme = context.theme
            HUD.icon(canvas, context, "idle", center: Point(160, 90), size: 24, tone: .dim)
            canvas.text("SESSION GONE", at: Point(160, 108), font: context.fonts.title, theme.text, align: .center)
            canvas.text("It was deleted or its host went away.", at: Point(160, 130), font: context.fonts.small, theme.textDim, align: .center)
            hits = CockpitStyle.actionBar(canvas, context, CockpitStyle.barRect, [.init(id: "back", label: "Back", icon: "back")], pressed: nav.pressed)
            return
        }
        let theme = context.theme
        let fonts = context.fonts
        let status = session.status
        let tone = CockpitStyle.tone(status)
        let host = CockpitStyle.hostName(state, session.host)
        HUD.header(canvas, context, title: session.projectName, trailing: host.uppercased())

        // Who and where.
        let children = state.children(of: ref)
        let identity = Rect(4, 25, 312, 50)
        HUD.avatar(canvas, context, id: CockpitStyle.faceID(ref), Rect(identity.x + 2, identity.y + 1, 48, 48))
        var text = Rect(identity.x + 56, identity.y, identity.w - 56, identity.h)
        if !children.isEmpty || session.parentID != nil {
            let tile = text.sliceRight(70)
            relationTile(canvas, context, tile, children: children, isChild: session.parentID != nil && children.isEmpty)
            _ = text.sliceRight(4)
        }
        canvas.text(session.displayTitle, at: Point(text.x, text.y), font: fonts.labelBold, theme.text, maxWidth: text.w)
        let model = session.model?.id ?? "default model"
        let agentName = session.kind == .openCode ? (session.agent ?? "agent") : session.kind.displayName
        // An agent run by another app says so: `Claude Code in T3 · model`.
        let app = CockpitStyle.appTag(session).map { " in \($0)" } ?? ""
        canvas.text("\(agentName)\(app) · \(model)", at: Point(text.x, text.y + 18), font: fonts.small, theme.textDim, maxWidth: text.w)
        let chipLevel = status == .needsYou ? 0.55 + 0.45 * context.pulse(period: 1.4) : 1
        var chipW = CockpitStyle.chip(canvas, context, at: Point(text.x, text.y + 33), text: status.label, tone: tone, level: chipLevel)
        if let run = runTime(session, state) {
            chipW += 4 + canvas.text(run, at: Point(text.x + chipW + 4, text.y + 33), font: fonts.small, tone.color(theme))
        }
        var where_ = session.directory.map { CockpitStyle.middleTruncated($0, font: fonts.small, width: text.w - chipW - 8) } ?? host
        if session.parentID != nil { where_ = "subagent · " + where_ }
        canvas.text(where_, at: Point(text.x + chipW + 6, text.y + 33), font: fonts.small, theme.textDim, maxWidth: text.w - chipW - 6)

        // Now: one line, with the tool's icon.
        let now = Rect(4, 77, 312, 18)
        canvas.fill(now, tone.color(theme).faded(0.10))
        canvas.fill(Rect(now.x, now.y, 2, now.h), tone.color(theme))
        HUD.icon(canvas, context, CockpitStyle.activityIcon(session), at: Point(now.x + 5, now.y + 1), size: 16, tone: tone)
        let activityTone: HUD.Tone = status == .idle || status == .done ? .dim : tone
        canvas.text(session.activityLine, at: Point(now.x + 25, now.y + 3), font: fonts.small, activityTone.color(theme), maxWidth: now.w - 30)
        if status.isActive {
            // The same scan light the overview rows carry: it is alive.
            let phase = (context.time / 1.6).truncatingRemainder(dividingBy: 1)
            let x = now.x + Int(Double(now.w + 40) * phase) - 40
            canvas.withClip(Rect(now.x, now.maxY - 1, now.w, 1)) {
                canvas.fill(Rect(x, now.maxY - 1, 40, 1), tone.color(theme))
            }
        }

        // Output tail and numbers.
        let lower = Rect(4, 97, 312, 91)
        var left = lower
        let side = left.sliceRight(100)
        _ = left.sliceRight(4)
        // A flat, sunken terminal: cheaper on the wire than a painted panel
        // and reads more like a console.
        canvas.fill(left, theme.panel)
        canvas.fill(Rect(left.x, left.y, left.w, 1), theme.edge)
        canvas.fill(Rect(left.x, left.maxY - 1, left.w, 1), theme.edge)
        canvas.fill(Rect(left.x, left.y, 2, left.h), tone.color(theme).faded(0.6))
        let caption = session.queuedPrompts > 0 ? "OUTPUT · \(session.queuedPrompts) QUEUED" : "OUTPUT"
        canvas.text(caption, at: Point(left.x + 6, left.y + 3), font: fonts.tiny, theme.textDim)
        CockpitStyle.terminal(canvas, context, Rect(left.x + 6, left.y + 13, left.w - 9, left.h - 15), session: session)
        stats(canvas, context, side, session: session, state: state)

        // Actions.
        // Only what this session's agent can actually do from here.
        let can = session.capabilities
        var buttons: [CockpitStyle.BarButton] = [.init(id: "back", label: "Back", icon: "back", width: 48)]
        let askable = state.attention.contains { item in
            item.session == ref || state.session(item.session)?.parentID == ref.id && item.session.host == ref.host
        }
        if session.needsYou && (askable || can.contains(.reply)) {
            buttons.append(.init(id: "answer", label: "Answer", tone: .warn, enabled: askable))
        } else if session.waitingFor != nil {
            // Not answerable here: say where it is.
            buttons.append(.init(id: "terminal", label: session.via.map { "In \($0)" } ?? "In terminal", tone: .warn, enabled: false))
        } else if can.contains(.reply) {
            buttons.append(.init(id: "reply", label: "Reply", tone: .accent))
        }
        if nav.canOpen(ref) {
            buttons.append(.init(id: "front", label: "On Mac", tone: .accent2))
        }
        if can.contains(.stop) {
            buttons.append(.init(id: "stop", label: "Stop", tone: .danger, enabled: session.isRunning && !confirmingStop))
        }
        if buttons.count == 1 {
            // Hooks report and ask; they cannot steer. Say so instead of
            // offering buttons that would only fail.
            buttons.append(.init(id: "watch", label: "Watch only", tone: .dim, enabled: false))
        }
        hits.merge(CockpitStyle.actionBar(canvas, context, CockpitStyle.barRect, buttons, pressed: confirmingStop ? nil : nav.pressed)) { $1 }

        if confirmingStop {
            stopSheet(canvas, context, session: session)
        }
    }

    private func relationTile(_ canvas: Canvas, _ context: RenderContext, _ tile: Rect, children: [CockpitSession], isChild: Bool) {
        let theme = context.theme
        let fonts = context.fonts
        let running = children.contains { $0.status.isActive }
        let waiting = children.contains { $0.needsYou }
        let tone: HUD.Tone = waiting ? .warn : (running ? .accent : .dim)
        HUD.button(canvas, context, tile, label: "", tone: tone, pressed: isPressed(tile))
        if isChild {
            HUD.icon(canvas, context, "back", center: Point(tile.midX, tile.y + 17), size: 16, tone: .accent)
            canvas.text("PARENT", at: Point(tile.midX, tile.y + 29), font: fonts.tiny, theme.text, align: .center)
            hits["parent"] = tile
        } else {
            canvas.text("\(children.count)", at: Point(tile.midX, tile.y + 9), font: fonts.labelBold, tone.color(theme), align: .center)
            canvas.text(children.count == 1 ? "SUBAGENT" : "SUBAGENTS", at: Point(tile.midX, tile.y + 29), font: fonts.tiny, theme.textDim, align: .center)
            hits["children"] = tile
        }
    }

    private func stats(_ canvas: Canvas, _ context: RenderContext, _ rect: Rect, session: CockpitSession, state: CockpitState) {
        let theme = context.theme
        let content = HUD.panel(canvas, context, rect, title: "tok/s", tone: .dim)
        let rate = session.currentTokenRate(at: state.now)
        let spark = Rect(content.x, content.y + 2, content.w, 34)
        HUD.sparkline(canvas, context, spark, values: session.tokenRate.perSecond(at: state.now), tone: session.isRunning ? .accent : .dim)
        canvas.text(CockpitStyle.rate(rate), at: Point(content.maxX, content.y - 11), font: context.fonts.tiny, session.isRunning ? theme.accent : theme.textDim, align: .right)
        let y = spark.maxY + 4
        let half = content.w / 2
        CockpitStyle.figure(canvas, context, at: Point(content.x, y), label: "cost", value: session.capabilities.contains(.reportsCost) || session.cost > 0 ? Format.cost(session.cost) : "n/a", tone: .warn, width: half)
        CockpitStyle.figure(canvas, context, at: Point(content.x + half, y), label: "tokens", value: Format.tokens(session.tokens.total), tone: .accent, width: content.w - half)
    }

    /// The current run's clock, or how long the last run took.
    private func runTime(_ session: CockpitSession, _ state: CockpitState) -> String? {
        if let duration = session.runDuration(at: state.now) { return CockpitStyle.clock(duration) }
        if let start = session.runStartedAt, let end = session.runEndedAt, end >= start {
            return "ran " + CockpitStyle.clock(end.timeIntervalSince(start))
        }
        return nil
    }

    private func stopSheet(_ canvas: Canvas, _ context: RenderContext, session: CockpitSession) {
        let theme = context.theme
        var body = HUD.sheet(canvas, context, Rect(14, 32, 292, 196), title: "Stop this run?", tone: .danger)
        HUD.icon(canvas, context, "stop", at: Point(body.x, body.y + 2), size: 24, tone: .danger)
        canvas.text(session.displayTitle, at: Point(body.x + 32, body.y), font: context.fonts.labelBold, theme.text, maxWidth: body.w - 32)
        canvas.paragraph(
            "Interrupts the agent now. Work so far is kept; queued messages wait for the next run.",
            in: Rect(body.x + 32, body.y + 20, body.w - 32, 52), font: context.fonts.small, theme.textDim, maxLines: 4)
        // STOP sits on the left here, away from where the bar's STOP button
        // was, so a double tap cannot confirm by accident.
        let bar = body.sliceBottom(46)
        let rects = CockpitStyle.actionBar(canvas, context, bar, [
            .init(id: "confirm-stop", label: "Stop run", tone: .danger),
            .init(id: "keep", label: "Keep going", tone: .accent),
        ], pressed: nav.pressed)
        hits.merge(rects) { $1 }
    }

    // MARK: Input

    override func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        if confirmingStop {
            guard case .tap(let point) = gesture else { return false }
            if hits["confirm-stop"]?.contains(point) == true {
                confirmingStop = false
                stop()
            } else if hits["keep"]?.contains(point) == true {
                confirmingStop = false
            } else {
                return false
            }
            return true
        }
        switch gesture {
        case .tap(let point):
            guard let id = hits.first(where: { $0.value.contains(point) })?.key else { return false }
            return tapped(id)
        case .swipe(.down, _):
            nav.pop()
            return true
        default:
            return false
        }
    }

    private func tapped(_ id: String) -> Bool {
        let state = nav.store.state
        switch id {
        case "back":
            nav.pop()
        case "reply":
            nav.push(QuickReplyPane(nav: nav, ref: ref))
        case "answer":
            // This session's oldest request, or one of its subagents'.
            let mine = state.attention.first { item in
                item.session == ref || state.session(item.session)?.parentID == ref.id && item.session.host == ref.host
            }
            if let item = mine { nav.push(nav.pane(for: item)) }
        case "front":
            if let url = CockpitNavigator.deepLink(ref) {
                nav.openURL?(url)
                nav.actions.show(CockpitToast(kind: .ok, text: "Opened on the Mac"))
            }
        case "stop":
            confirmingStop = true
        case "children":
            let children = state.children(of: ref)
            if children.count == 1 {
                nav.push(SessionDetailPane(nav: nav, ref: children[0].ref))
            } else if !children.isEmpty {
                nav.push(ChildListPane(nav: nav, parent: ref))
            }
        case "parent":
            if let parent = state.session(ref)?.parentID {
                let parentRef = SessionRef(host: ref.host, id: parent)
                // Going "up" from a child we came to from its parent is just back.
                if let below = nav.stack.dropLast().last as? SessionDetailPane, below.ref == parentRef {
                    nav.pop()
                } else {
                    nav.push(SessionDetailPane(nav: nav, ref: parentRef))
                }
            }
        default:
            return false
        }
        return true
    }

    private func stop() {
        let store = nav.store
        let ref = self.ref
        nav.actions.run(busy: "Stopping", done: "Stopped") {
            try await store.interrupt(ref)
        }
    }

    /// Test hook: asks for the stop confirmation as the STOP button does.
    func requestStop() { confirmingStop = true }
}

/// The subagents of one session, as rows.
final class ChildListPane: CockpitPane {
    let parent: SessionRef
    private var offset = 0
    private var rowHits: [(Rect, SessionRef)] = []
    private var backRect: Rect?

    init(nav: CockpitNavigator, parent: SessionRef) {
        self.parent = parent
        super.init(nav: nav)
    }

    override func framesPerSecond(_ state: CockpitState) -> Int {
        state.children(of: parent).contains { $0.status.isActive } ? 8 : 0
    }

    override func draw(_ canvas: Canvas, _ context: RenderContext, _ state: CockpitState) {
        HUD.background(canvas, context)
        let title = state.session(parent)?.displayTitle ?? "Subagents"
        HUD.header(canvas, context, title: "Subagents", trailing: nil)
        canvas.text(title, at: Point(8, 26), font: context.fonts.small, context.theme.textDim, maxWidth: 300)
        let children = state.children(of: parent)
        offset = max(0, min(offset, children.count - 2))
        rowHits = []
        var y = 42
        for child in children.dropFirst(offset).prefix(2) {
            let rect = Rect(4, y, children.count > 2 ? 304 : 312, CockpitStyle.rowHeight)
            CockpitStyle.sessionRow(canvas, context, rect, session: child, state: state, children: state.children(of: child.ref).count, pressed: isPressed(rect), showFace: false)
            rowHits.append((rect, child.ref))
            y += CockpitStyle.rowHeight + 3
        }
        if children.count > 2 {
            CockpitStyle.scrollbar(canvas, context, Rect(311, 44, 4, 100), offset: offset, visible: 2, total: children.count)
            canvas.text("\(children.count) SUBAGENTS · SWIPE UP/DOWN", at: Point(160, 154), font: context.fonts.tiny, context.theme.textDim, align: .center)
        }
        backRect = CockpitStyle.actionBar(canvas, context, CockpitStyle.barRect, [.init(id: "back", label: "Back", icon: "back")], pressed: nav.pressed)["back"]
    }

    override func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        switch gesture {
        case .tap(let point):
            if backRect?.contains(point) == true {
                nav.pop()
                return true
            }
            guard let hit = rowHits.first(where: { $0.0.contains(point) }) else { return false }
            nav.push(SessionDetailPane(nav: nav, ref: hit.1))
            return true
        case .swipe(.up, _):
            offset += 1
            return true
        case .swipe(.down, _):
            offset = max(0, offset - 1)
            return true
        default:
            return false
        }
    }
}
