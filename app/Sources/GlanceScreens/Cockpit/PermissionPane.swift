import Foundation
import GlanceCockpit
import GlanceCore

/// An agent asks to do something: who, exactly what, and three big answers.
/// After answering, the next pending request (if any) takes its place.
final class PermissionPane: CockpitPane {
    let permission: PendingPermission
    private(set) var hits: [String: Rect] = [:]
    /// Set once a reply is sent, so a second tap cannot answer twice.
    private(set) var sent: PermissionDecision?
    /// Whether the last draw showed the whole request (and the rules an
    /// "always" would save). Until it has, only Deny is offered.
    private(set) var canShowWhole = false
    private(set) var canShowRules = false

    /// `text` with every control, format (zero-width, bidi override) and
    /// line/paragraph separator character except the newline made visible
    /// as `?`, so nothing in it can hide or reorder what the board shows.
    static func visible(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control where scalar != "\n", .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate:
                out.append("?")
            default:
                out.append(scalar)
            }
        }
        return String(out)
    }

    init(nav: CockpitNavigator, permission: PendingPermission) {
        self.permission = permission
        super.init(nav: nav)
    }

    override func framesPerSecond(_ state: CockpitState) -> Int { 4 }

    override func refresh(_ state: CockpitState) {
        // Answered elsewhere (another board, the terminal) or its run ended.
        guard sent == nil, !nav.actions.isBusy else { return }
        let stillPending = state.session(permission.session)?.permissions.contains { $0.id == permission.id } ?? false
        if !stillPending { nav.advance(from: self, answered: permission.id) }
    }

    override func draw(_ canvas: Canvas, _ context: RenderContext, _ state: CockpitState) {
        let theme = context.theme
        let fonts = context.fonts
        HUD.background(canvas, context)
        let queue = state.attention
        let position = (queue.firstIndex { $0.id == permission.id } ?? 0) + 1
        HUD.header(canvas, context, title: "Permission", trailing: queue.count > 1 ? "\(position) of \(queue.count)" : nil)

        // Who is asking.
        let session = state.session(permission.session)
        let who = Rect(4, 25, 312, 46)
        HUD.avatar(canvas, context, id: CockpitStyle.faceID(permission.session), Rect(who.x + 2, who.y + 1, 44, 44))
        let text = Rect(who.x + 52, who.y + 2, who.w - 52, who.h)
        // A short window (Codex asks in its terminal after it) counts down;
        // otherwise show how long the agent has been waiting.
        let left = permission.expiresAt.map { $0.timeIntervalSince(state.now) }
        let waited = left.flatMap { $0 <= 90 ? "\(max(0, Int($0.rounded(.up))))s left" : nil }
            ?? CockpitStyle.clock(state.now.timeIntervalSince(permission.askedAt))
        let waitedW = fonts.small.width(of: waited)
        canvas.text(waited, at: Point(text.maxX, text.y + 2), font: fonts.small, theme.warn, align: .right)
        canvas.text(session?.displayTitle ?? permission.session.id, at: Point(text.x, text.y), font: fonts.labelBold, theme.text, maxWidth: text.w - waitedW - 8)
        let agentName = session.map { $0.kind == .openCode ? $0.agent : $0.kind.displayName } ?? nil
        let hostPart = session?.machine?.lowercased() ?? CockpitStyle.hostName(state, permission.session.host).lowercased()
        let place = [session?.projectName, session?.kind == .openCode || session == nil ? hostPart : session?.machine?.lowercased(), agentName]
            .compactMap { $0 }.joined(separator: " · ")
        canvas.text(place, at: Point(text.x, text.y + 18), font: fonts.small, theme.textDim, maxWidth: text.w)
        canvas.text("WANTS TO", at: Point(text.x, text.y + 32), font: fonts.tiny, theme.warn)

        // Exactly what.
        let ask = Rect(4, 73, 312, 113)
        var body = HUD.panel(canvas, context, ask, title: permission.title, tone: .warn, highlighted: true)
        body = body.inset(dx: 2, dy: 0)
        let iconBox = Rect(body.x, body.y + 2, 24, 24)
        HUD.icon(canvas, context, CockpitStyle.permissionIcon(permission.action), at: iconBox.origin, size: 24, tone: .warn)
        let badgeW = CockpitStyle.chip(canvas, context, at: Point(iconBox.maxX + 6, body.y + 8), text: permission.action, tone: .accent2)
        _ = badgeW
        let detailFont = fonts.body
        let detailRect = Rect(body.x, body.y + 30, body.w, body.h - 30)
        let saveLine = permission.savePatterns.isEmpty ? nil : "ALWAYS ALLOWS: " + permission.savePatterns.joined(separator: ", ")
        let maxLines = max(1, (detailRect.h - (saveLine == nil ? 0 : 12)) / detailFont.lineHeight)
        // What is approved must be what is seen. A command that does not fit
        // (or hides text in control or invisible characters) can be denied
        // here but only allowed in the terminal, where it is shown whole.
        let shown = PermissionPane.visible(permission.detail)
        let allLines = detailFont.wrap(shown, width: detailRect.w)
        let fits = shown == permission.detail && allLines.count <= maxLines
        let saveFits = saveLine.map { fonts.tiny.width(of: $0) <= detailRect.w && PermissionPane.visible($0) == $0 } ?? true
        canShowWhole = fits
        canShowRules = saveFits
        let lines = CockpitStyle.wrap(shown, font: detailFont, width: detailRect.w, maxLines: fits ? maxLines : max(1, maxLines - 1))
        for (i, line) in lines.enumerated() {
            canvas.text(line, at: Point(detailRect.x, detailRect.y + i * detailFont.lineHeight), font: detailFont, theme.text)
        }
        if !fits {
            canvas.text("TOO LONG HERE: ALLOW IT IN THE TERMINAL", at: Point(detailRect.x, detailRect.y + lines.count * detailFont.lineHeight + 2), font: fonts.tiny, theme.warn, maxWidth: detailRect.w)
        }
        if let saveLine {
            canvas.text(saveLine, at: Point(detailRect.x, ask.maxY - 18), font: fonts.tiny, theme.textDim, maxWidth: detailRect.w)
        }

        // Answers: wide, tall and well apart; deny at the far end.
        let busy = sent != nil
        // Only the answers this agent accepts (Codex has no "always").
        var buttons: [CockpitStyle.BarButton] = [.init(id: "back", label: "Back", icon: "back", width: 46)]
        if permission.options.contains(.once) {
            buttons.append(.init(id: "once", label: sent == .once ? "Allowing" : "Allow", tone: .ok, enabled: !busy && canShowWhole))
        }
        if permission.options.contains(.always) {
            buttons.append(.init(id: "always", label: "Always", tone: .accent, enabled: !busy && canShowWhole && canShowRules))
        }
        if permission.options.contains(.reject) {
            buttons.append(.init(id: "reject", label: "Deny", tone: .danger, enabled: !busy))
        }
        hits = CockpitStyle.actionBar(canvas, context, CockpitStyle.barRect, buttons, pressed: nav.pressed)
    }

    override func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        switch gesture {
        case .tap(let point):
            guard let id = hits.first(where: { $0.value.contains(point) })?.key else { return false }
            switch id {
            case "back": nav.pop()
            case "once" where canShowWhole: reply(.once)
            case "always" where permission.options.contains(.always) && canShowWhole && canShowRules: reply(.always)
            case "reject": reply(.reject)
            default: return false
            }
            return true
        case .swipe(.down, _):
            nav.pop()
            return true
        default:
            return false
        }
    }

    /// Sends `decision` for this request; on success the next pending
    /// request replaces this pane.
    func reply(_ decision: PermissionDecision) {
        guard sent == nil else { return }
        sent = decision
        let store = nav.store
        let permission = self.permission
        let done: String
        switch decision {
        case .once: done = "Allowed"
        case .always: done = "Always allowed"
        case .reject: done = "Denied"
        }
        nav.actions.run(busy: "Sending", done: done, {
            try await store.reply(to: permission, decision)
        }, onSuccess: { [weak self] in
            guard let self else { return }
            self.nav.advance(from: self, answered: permission.id)
        }, onFailure: { [weak self] error in
            guard let self else { return }
            if error.meansSettled {
                self.nav.advance(from: self, answered: permission.id)
            } else {
                self.sent = nil  // let the user try again
            }
        })
    }
}

extension Rect {
    var origin: Point { Point(x, y) }
}
