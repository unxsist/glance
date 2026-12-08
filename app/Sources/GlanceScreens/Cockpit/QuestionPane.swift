import Foundation
import GlanceCockpit
import GlanceCore

/// An agent's question: the text, its options as big tiles (paged four at a
/// time), multi-select where the form allows it, one field per page for
/// forms with several. Questions that need typing offer the Mac or a
/// dismissal instead.
final class QuestionPane: CockpitPane {
    let question: PendingQuestion
    /// Which field is showing.
    private(set) var fieldIndex = 0
    /// Which page of that field's options is showing.
    private(set) var page = 0
    /// Chosen option values per field key.
    private(set) var chosen: [String: [String]] = [:]
    private(set) var hits: [String: Rect] = [:]
    private(set) var optionHits: [(Rect, String)] = []
    private(set) var sent = false

    static let perPage = 4

    init(nav: CockpitNavigator, question: PendingQuestion) {
        self.question = question
        super.init(nav: nav)
    }

    var field: FormField? { question.fields.indices.contains(fieldIndex) ? question.fields[fieldIndex] : nil }

    /// Fields that have options to tap; free-text-only fields cannot be
    /// answered here.
    var needsTyping: Bool {
        question.fields.isEmpty || question.fields.contains { ($0.options ?? []).isEmpty }
    }

    var pageCount: Int {
        let options = field?.options?.count ?? 0
        return max(1, (options + Self.perPage - 1) / Self.perPage)
    }

    var isLastField: Bool { fieldIndex >= question.fields.count - 1 }

    /// Every field has a choice.
    var isComplete: Bool {
        question.fields.allSatisfy { !(chosen[$0.key] ?? []).isEmpty }
    }

    override func framesPerSecond(_ state: CockpitState) -> Int { 0 }

    override func refresh(_ state: CockpitState) {
        guard !sent, !nav.actions.isBusy else { return }
        let stillPending = state.session(question.session)?.questions.contains { $0.id == question.id } ?? false
        if !stillPending { nav.advance(from: self, answered: question.id) }
    }

    override func draw(_ canvas: Canvas, _ context: RenderContext, _ state: CockpitState) {
        let theme = context.theme
        let fonts = context.fonts
        HUD.background(canvas, context)
        hits = [:]
        optionHits = []
        let multiField = question.fields.count > 1
        HUD.header(canvas, context, title: "Question", trailing: multiField ? "\(fieldIndex + 1) of \(question.fields.count)" : nil)

        // Who asks, in one line.
        let session = state.session(question.session)
        HUD.icon(canvas, context, "needs-you", at: Point(6, 25), size: 16, tone: .warn)
        let who = [session?.displayTitle, session?.projectName].compactMap { $0 }.joined(separator: " · ")
        let waited = CockpitStyle.clock(state.now.timeIntervalSince(question.askedAt))
        canvas.text(waited, at: Point(314, 27), font: fonts.small, theme.warn, align: .right)
        canvas.text(who, at: Point(26, 27), font: fonts.small, theme.textDim, maxWidth: 250)

        if needsTyping {
            typing(canvas, context, state)
            return
        }
        guard let field else { return }

        // The question.
        let questionRect = Rect(6, 43, 308, 38)
        let header = field.title.map { $0.uppercased() + (field.allowsMultiple ? " · PICK ANY" : "") }
        var textTop = questionRect.y
        if let header {
            canvas.text(header, at: Point(questionRect.x, textTop), font: fonts.tiny, field.allowsMultiple ? theme.accent2 : theme.accent, maxWidth: questionRect.w)
            textTop += 9
        }
        let lines = CockpitStyle.wrap(field.prompt, font: fonts.label, width: questionRect.w, maxLines: header == nil ? 2 : 2)
        for (i, line) in lines.enumerated() {
            canvas.text(line, at: Point(questionRect.x, textTop + i * 15), font: fonts.label, theme.text)
        }

        // Options, four per page.
        let options = field.options ?? []
        page = min(page, pageCount - 1)
        let grid = Rect(4, 86, 312, 100)
        let cellW = (grid.w - 4) / 2, cellH = 48
        let selected = Set(chosen[field.key] ?? [])
        for (i, option) in options.dropFirst(page * Self.perPage).prefix(Self.perPage).enumerated() {
            let cell = Rect(grid.x + (i % 2) * (cellW + 4), grid.y + (i / 2) * (cellH + 4), cellW, cellH)
            optionTile(canvas, context, cell, option: option, on: selected.contains(option.value), multiple: field.allowsMultiple)
            optionHits.append((cell, option.value))
        }

        // Actions.
        var buttons: [CockpitStyle.BarButton] = [
            .init(id: "back", label: "Back", icon: "back", width: 46),
            .init(id: "skip", label: "Skip", tone: .dim, enabled: !sent),
        ]
        if pageCount > 1 {
            buttons.append(.init(id: "more", label: "More \(page + 1)/\(pageCount)", tone: .accent2))
        }
        let ready = !(chosen[field.key] ?? []).isEmpty
        if isLastField {
            buttons.append(.init(id: "send", label: sent ? "Sending" : "Send", tone: .ok, enabled: ready && isComplete && !sent))
        } else {
            buttons.append(.init(id: "next", label: "Next", tone: .accent, enabled: ready))
        }
        hits = CockpitStyle.actionBar(canvas, context, CockpitStyle.barRect, buttons, pressed: nav.pressed)
    }

    private func optionTile(_ canvas: Canvas, _ context: RenderContext, _ cell: Rect, option: FormOption, on: Bool, multiple: Bool) {
        let theme = context.theme
        let fonts = context.fonts
        let down = isPressed(cell)
        let tone: HUD.Tone = on ? (multiple ? .accent2 : .ok) : .accent
        var content = HUD.frame(canvas, context, "row", cell, tone: on || down ? tone : .dim) ?? cell.inset(dx: 8, dy: 4)
        if on || down {
            _ = HUD.frame(canvas, context, "row", cell, tone: tone, opacity: down ? 1 : 0.7)
        }
        // A check well on the left: a box for multi-select, a ring for single.
        let well = content.sliceLeft(18)
        let mark = Rect(well.x, well.midY - 7, 14, 14)
        if on {
            HUD.icon(canvas, context, "done", at: Point(mark.x - 1, mark.y - 1), size: 16, tone: tone)
        } else if multiple {
            canvas.stroke(mark.inset(1), theme.textDim)
        } else {
            canvas.ring(center: Point(mark.midX, mark.midY), radius: 6, thickness: 1.2, startDegrees: 0, endDegrees: 360, theme.textDim)
        }
        _ = content.sliceLeft(2)
        let hasDescription = !(option.description ?? "").isEmpty
        let labelY = hasDescription ? content.y : content.midY - fonts.labelBold.lineHeight / 2
        canvas.text(option.label, at: Point(content.x, labelY), font: fonts.labelBold, on ? tone.color(theme) : theme.text, maxWidth: content.w)
        if let description = option.description, hasDescription {
            canvas.text(description, at: Point(content.x, content.y + 19), font: fonts.small, theme.textDim, maxWidth: content.w)
        }
    }

    private func typing(_ canvas: Canvas, _ context: RenderContext, _ state: CockpitState) {
        let theme = context.theme
        let fonts = context.fonts
        let panel = HUD.panel(canvas, context, Rect(4, 44, 312, 142), title: "needs a typed answer", tone: .warn, highlighted: true)
        let prompt = question.fields.first?.prompt ?? question.title
        let lines = CockpitStyle.wrap(prompt, font: fonts.label, width: panel.w, maxLines: 3)
        for (i, line) in lines.enumerated() {
            canvas.text(line, at: Point(panel.x, panel.y + 2 + i * 16), font: fonts.label, theme.text)
        }
        let kind = state.session(question.session)?.kind ?? .openCode
        let hint = nav.canOpen(question.session)
            ? "There is no keyboard here. Open the session on the Mac to type, or dismiss the question."
            : kind == .openCode
                ? "There is no keyboard here. Answer it in OpenCode on \(CockpitStyle.hostName(state, question.session.host)), or dismiss it."
                : "There is no keyboard here. Answer it in \(kind.displayName)'s terminal, or dismiss it."
        canvas.paragraph(hint, in: Rect(panel.x, panel.y + 56, panel.w, panel.h - 56), font: fonts.small, theme.textDim, maxLines: 4)

        var buttons: [CockpitStyle.BarButton] = [.init(id: "back", label: "Back", icon: "back", width: 46)]
        if nav.canOpen(question.session) { buttons.append(.init(id: "mac", label: "Open on Mac", tone: .accent2)) }
        buttons.append(.init(id: "skip", label: "Dismiss", tone: .danger, enabled: !sent))
        hits = CockpitStyle.actionBar(canvas, context, CockpitStyle.barRect, buttons, pressed: nav.pressed)
    }

    // MARK: Input

    override func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        switch gesture {
        case .tap(let point):
            if let option = optionHits.first(where: { $0.0.contains(point) })?.1 {
                toggle(option)
                return true
            }
            guard let id = hits.first(where: { $0.value.contains(point) })?.key else { return false }
            switch id {
            case "back": nav.pop()
            case "skip": dismiss()
            case "more": page = (page + 1) % pageCount
            case "next": nextField()
            case "send": send()
            case "mac":
                if let url = CockpitNavigator.deepLink(question.session) {
                    nav.openURL?(url)
                    nav.actions.show(CockpitToast(kind: .ok, text: "Opened on the Mac"))
                }
            default: return false
            }
            return true
        case .swipe(.up, _) where pageCount > 1:
            page = min(pageCount - 1, page + 1)
            return true
        case .swipe(.down, _) where pageCount > 1 && page > 0:
            page -= 1
            return true
        case .swipe(.down, _):
            nav.pop()
            return true
        default:
            return false
        }
    }

    /// Picks (or, in multi-select, toggles) an option of the current field.
    func toggle(_ value: String) {
        guard let field, !sent else { return }
        var current = chosen[field.key] ?? []
        if field.allowsMultiple {
            if let index = current.firstIndex(of: value) {
                current.remove(at: index)
            } else if field.maxItems.map({ current.count < $0 }) ?? true {
                current.append(value)
            }
        } else {
            current = [value]
        }
        chosen[field.key] = current
        // Single choice on a multi-question form: move on by itself.
        if !field.allowsMultiple, !isLastField { nextField() }
    }

    func nextField() {
        guard !isLastField else { return }
        fieldIndex += 1
        page = 0
    }

    /// The answer payload: a string per single-choice field, an array of
    /// strings per multi-select field.
    var answer: [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        for field in question.fields {
            let values = chosen[field.key] ?? []
            guard !values.isEmpty else { continue }
            out[field.key] = field.allowsMultiple ? .array(values.map(JSONValue.string)) : .string(values[0])
        }
        return out
    }

    func send() {
        guard !sent, isComplete else { return }
        sent = true
        let store = nav.store
        let question = self.question
        let answer = self.answer
        nav.actions.run(busy: "Sending", done: "Answered", {
            try await store.answer(question, answer)
        }, onSuccess: { [weak self] in
            guard let self else { return }
            self.nav.advance(from: self, answered: question.id)
        }, onFailure: { [weak self] error in
            guard let self else { return }
            if error.meansSettled { self.nav.advance(from: self, answered: question.id) } else { self.sent = false }
        })
    }

    /// Declines the question; the agent sees it dismissed.
    func dismiss() {
        guard !sent else { return }
        sent = true
        let store = nav.store
        let question = self.question
        nav.actions.run(busy: "Dismissing", done: "Dismissed", {
            try await store.cancel(question)
        }, onSuccess: { [weak self] in
            guard let self else { return }
            self.nav.advance(from: self, answered: question.id)
        }, onFailure: { [weak self] error in
            guard let self else { return }
            if error.meansSettled { self.nav.advance(from: self, answered: question.id) } else { self.sent = false }
        })
    }
}
