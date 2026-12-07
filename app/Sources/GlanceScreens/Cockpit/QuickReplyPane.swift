import Foundation
import GlanceCockpit
import GlanceCore

/// Canned replies for one session as big keys. Tap sends with the reply's
/// own delivery (steer the running agent, or queue after the run); a long
/// press sends it the other way.
final class QuickReplyPane: CockpitPane {
    let ref: SessionRef
    private(set) var page = 0
    private(set) var hits: [(Rect, Int)] = []
    private(set) var barHits: [String: Rect] = [:]
    /// Index of the reply being sent.
    private(set) var sending: Int?

    /// Keys per page: a 2x3 grid, the action bar below.
    static let perPage = 6

    init(nav: CockpitNavigator, ref: SessionRef) {
        self.ref = ref
        super.init(nav: nav)
    }

    var replies: [QuickReply] { nav.config.current(at: nav.time).replies }

    var pageCount: Int { max(1, (replies.count + Self.perPage - 1) / Self.perPage) }

    override func draw(_ canvas: Canvas, _ context: RenderContext, _ state: CockpitState) {
        let theme = context.theme
        let fonts = context.fonts
        HUD.background(canvas, context)
        let session = state.session(ref)
        HUD.header(canvas, context, title: "Quick reply", trailing: pageCount > 1 ? "\(page + 1) of \(pageCount)" : nil)
        let running = session?.isRunning ?? false
        let mode = running ? "HOLD: STEER/QUEUE SWAP" : "STARTS A NEW RUN"
        let modeW = canvas.text(mode, at: Point(314, 28), font: fonts.tiny, running ? theme.accent : theme.textDim, align: .right)
        canvas.text("TO", at: Point(8, 28), font: fonts.tiny, theme.textDim)
        canvas.text(session?.displayTitle ?? ref.id, at: Point(22, 26), font: fonts.small, theme.text, maxWidth: 314 - modeW - 30)

        let all = replies
        page = min(page, pageCount - 1)
        hits = []
        let grid = Rect(4, 41, 312, 146)
        let cellW = (grid.w - 4) / 2, cellH = 46
        for (i, reply) in all.enumerated().dropFirst(page * Self.perPage).prefix(Self.perPage) {
            let slot = i - page * Self.perPage
            let cell = Rect(grid.x + (slot % 2) * (cellW + 4), grid.y + (slot / 2) * (cellH + 4), cellW, cellH)
            let queued = reply.delivery == .queue
            let busy = sending == i
            HUD.button(canvas, context, cell, label: busy ? "Sending" : reply.label, tone: queued ? .accent2 : .accent,
                       pressed: busy || (sending == nil && isPressed(cell)), enabled: sending == nil || busy)
            if queued && running {
                // Queued replies wait for the run to end; say so on the key.
                canvas.text("AFTER RUN", at: Point(cell.maxX - 12, cell.maxY - 13), font: fonts.tiny, theme.accent2.faded(0.8), align: .right)
            }
            hits.append((cell, i))
        }
        if all.isEmpty {
            canvas.paragraph("No quick replies. Add some to ~/.config/glance/replies.json.", in: grid.inset(12), font: fonts.small, theme.textDim)
        }

        var buttons: [CockpitStyle.BarButton] = [.init(id: "back", label: "Back", icon: "back", width: 70)]
        if pageCount > 1 { buttons.append(.init(id: "more", label: "More replies", tone: .accent2)) }
        barHits = CockpitStyle.actionBar(canvas, context, CockpitStyle.barRect, buttons, pressed: nav.pressed)
    }

    override func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        switch gesture {
        case .tap(let point):
            if let index = hits.first(where: { $0.0.contains(point) })?.1 {
                send(index, flip: false)
                return true
            }
            if barHits["back"]?.contains(point) == true {
                nav.pop()
                return true
            }
            if barHits["more"]?.contains(point) == true {
                page = (page + 1) % pageCount
                return true
            }
            return false
        case .longPress(let point):
            guard let index = hits.first(where: { $0.0.contains(point) })?.1 else { return false }
            send(index, flip: true)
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

    /// Sends reply `index`; `flip` swaps steer and queue.
    func send(_ index: Int, flip: Bool) {
        let all = replies
        guard sending == nil, all.indices.contains(index) else { return }
        var reply = all[index]
        if flip { reply.delivery = reply.delivery == .steer ? .queue : .steer }
        sending = index
        let store = nav.store
        let ref = self.ref
        let running = store.state.session(ref)?.isRunning ?? false
        let done = !running ? "Sent: \(reply.label)" : (reply.delivery == .queue ? "Queued: \(reply.label)" : "Steered: \(reply.label)")
        let message = reply
        nav.actions.run(busy: "Sending", done: done, {
            try await store.send(message, to: ref)
        }, onSuccess: { [weak self] in
            guard let self else { return }
            self.sending = nil
            self.nav.remove(self)
        }, onFailure: { [weak self] _ in
            self?.sending = nil
        })
    }
}
