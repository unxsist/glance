import Foundation
import GlanceCockpit
import GlanceCore

/// A programmable macro deck: pages of big painted keys that run commands,
/// open things, press keys, call webhooks, change pages or launch agents,
/// and light up from live state. Configured in `~/.config/glance/deck.json`
/// (see docs/deck.md); without the file it shows a built-in deck.
///
/// Tap a key to fire it; keys marked `"confirm": "hold"` fire on a long
/// press, and a key's `hold` action runs on a long press. Swipe up or down
/// for the next or previous page.
public final class DeckScreen: Screen {
    public let id = "deck"
    public let title = "DECK"

    let runtime: DeckRuntime
    let source: DeckSource
    let services: DeskServices
    public private(set) var pageIndex = 0
    private var pressed: Point?
    private(set) var hits: [(rect: Rect, slot: Int)] = []
    private(set) var sheetHits: [String: Rect] = [:]
    private var banner: Banner?
    private var time = 0.0
    private var shownErrors: String?
    private var announced = Set<String>()
    /// The source's built-in deck is trusted; a file's code-running keys need approval.
    private var trustedSource: Bool { !source.fromFile }

    enum Sheet {
        /// First use of a key from the file: shows everything it does.
        case approve(DeckKey, id: String, action: DeckAction?, side: Int)
        /// `"confirm": true`.
        case confirm(DeckKey, id: String, action: DeckAction, side: Int)
        /// The file's problems.
        case problems([String])
    }

    private(set) var sheet: Sheet? {
        didSet {
            approvePage = 0
            approveSeenAll = false
            approveBox = nil
        }
    }
    /// The approval sheet's page of text, whether its last page has been
    /// shown, and the text box (tap to page) when it pages.
    private var approvePage = 0
    private var approveSeenAll = false
    private var approveBox: Rect?

    struct Banner {
        var text: String
        var tone: HUD.Tone
        var icon: String
        var shownAt: Double?
        var duration: Double
    }

    /// - Parameters:
    ///   - services: platform, runner, deck file, approvals.
    ///   - launch: starts an agent from a preset name (the cockpit).
    ///   - showPage: shows a Glance page on this board or another.
    public init(
        services: DeskServices, launch: (@Sendable (String) async throws -> String)? = nil,
        showPage: (@Sendable (String, String?) -> Bool)? = nil, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.services = services
        runtime = DeckRuntime(services: services, launch: launch, showPage: showPage, now: now)
        source = DeckSource(file: services.deckFile, defaults: DeckDefaults.document(for: services.platform.name))
    }

    /// A fixed deck, treated as coming from the file (approvals apply).
    init(services: DeskServices, fixed: DeckDocument, error: String? = nil, trustProblem: String? = nil, now: @escaping @Sendable () -> Date) {
        self.services = services
        runtime = DeckRuntime(services: services, now: now)
        source = DeckSource(fixed: fixed, error: error, trustProblem: trustProblem)
    }

    /// The page as the engine builds it: agents launch through the cockpit.
    public convenience init(environment env: ScreenEnvironment, services: DeskServices = .shared) {
        let cockpit = env.cockpit
        self.init(services: services, launch: { name in
            let presets = CockpitConfig.standard().presets
            guard let preset = presets.first(where: { $0.name.lowercased() == name.lowercased() }) else {
                throw DeskError("no preset called \(name)")
            }
            _ = try await cockpit.launch(preset)
            return "launched \(preset.title ?? preset.name)"
        }, showPage: env.showPage)
    }

    var document: DeckDocument { source.document }

    var pages: [DeckPage] { document.pages.isEmpty ? [DeckPage(name: "Deck", keys: [])] : document.pages }

    public var framesPerSecond: Int {
        if runtime.isAnimating { return 10 }
        if banner != nil { return 4 }
        let page = pages[min(pageIndex, pages.count - 1)]
        return page.keys.contains { $0?.state != nil } ? 1 : 0
    }

    public func setPressed(_ point: Point?) { pressed = point }

    /// The deck file was just written (by an editor in this process): every
    /// deck re-reads it the next time it draws, instead of within two
    /// seconds. Pair it with a redraw of the boards showing the deck.
    public static func fileChanged() { DeckSource.generation &+= 1 }

    // MARK: Keys

    static func keyID(page: Int, slot: Int, _ key: DeckKey) -> String { "\(page).\(slot)|\(key.fingerprint)" }

    /// Whether this key may run its commands now.
    func allowed(_ key: DeckKey) -> Bool {
        guard key.needsApproval, !trustedSource else { return true }
        return source.trustProblem == nil && services.approvals.isApproved(key)
    }

    /// The rect of every slot on a page.
    static func layout(_ page: DeckPage) -> [Rect] {
        let area = Rect(4, 25, 312, 211)
        let gap = 4
        let w = (area.w - gap * (page.columns - 1)) / page.columns
        let h = (area.h - gap * (page.rows - 1)) / page.rows
        var rects: [Rect] = []
        for slot in 0..<(page.columns * page.rows) {
            let c = slot % page.columns, r = slot / page.columns
            let x = area.x + c * (w + gap)
            let y = area.y + r * (h + gap)
            // The last column and row take the remainder so the grid fills the area.
            let cw = c == page.columns - 1 ? area.maxX - x : w
            let ch = r == page.rows - 1 ? area.maxY - y : h
            rects.append(Rect(x, y, cw, ch))
        }
        return rects
    }

    // MARK: Drawing

    public func draw(_ canvas: Canvas, _ context: RenderContext) {
        time = context.time
        source.refresh(at: context.time)
        if let request = runtime.takeDeckPageRequest() { showDeckPage(request) }
        pageIndex = min(pageIndex, pages.count - 1)
        let page = pages[pageIndex]
        announceProblems()

        HUD.background(canvas, context)
        let trailing = pages.count > 1 ? "\(pageIndex + 1)/\(pages.count)" : nil
        HUD.header(canvas, context, title: page.name, trailing: trailing)
        if !(document.warnings.isEmpty && source.error == nil) {
            // A small hazard tag after the title: the file has problems (tap the header).
            let font = context.fonts.title
            let x = 16 + font.width(of: page.name.uppercased()) + 8
            HUD.badge(canvas, context, at: Point(x, 5), text: source.error == nil ? "\(document.warnings.count) fix" : "file error", tone: .warn)
        }

        let rects = DeckScreen.layout(page)
        var visible: [(id: String, key: DeckKey)] = []
        hits = []
        for (slot, rect) in rects.enumerated() {
            guard slot < page.keys.count, let key = page.keys[slot] else {
                drawBlank(canvas, context, rect)
                continue
            }
            let id = DeckScreen.keyID(page: pageIndex, slot: slot, key)
            visible.append((id, key))
            hits.append((rect, slot))
            drawKey(canvas, context, rect, key: key, id: id)
        }
        if pages.count > 1 {
            CockpitStyle.scrollbar(canvas, context, Rect(317, 30, 2, 200), offset: pageIndex, visible: 1, total: pages.count)
        }
        runtime.poll(visible, allowed: allowed)
        drawBanner(canvas, context)
        if let sheet { drawSheet(canvas, context, sheet) }
    }

    private func drawBlank(_ canvas: Canvas, _ context: RenderContext, _ rect: Rect) {
        // An empty socket: just the faint corner ticks, so the grid still reads.
        XKit.brackets(canvas, rect.inset(6), context.theme.edge.faded(0.5), length: 5)
    }

    private func drawKey(_ canvas: Canvas, _ context: RenderContext, _ rect: Rect, key: DeckKey, id: String) {
        let theme = context.theme
        let fonts = context.fonts
        let status = runtime.status(id)
        let reading = status.reading
        let now = runtime.now()
        var tone = reading?.tone ?? key.tone
        var lit = reading?.lit ?? false
        var message: String?
        var resultIcon: String?
        // Faded: what the key shows is old, or the thing behind it is out of reach.
        var dimmed = reading?.dimmed ?? false
        if dimmed {
            tone = .dim
            lit = false
        }
        switch status.phase {
        case .running:
            lit = true
            dimmed = false
        case .done(let at, let text) where now.timeIntervalSince(at) < DeckRuntime.doneTime:
            tone = .ok
            lit = true
            resultIcon = "done"
            message = text
        case .failed(let at, let reason) where now.timeIntervalSince(at) < DeckRuntime.failedTime:
            tone = .danger
            lit = true
            resultIcon = "failed"
            message = reason
            // The banner says it in full; the key has room for a few words.
            let mark = "\(id)@\(at.timeIntervalSince1970)"
            if !announced.contains(mark) {
                announced.insert(mark)
                show("\(key.label): \(reason)", tone: .danger, icon: "failed", duration: 4)
            }
        default:
            break
        }
        let broken = key.problem != nil
        if broken { dimmed = false }
        let pendingApproval = key.needsApproval && !trustedSource && !services.approvals.isApproved(key)
        let blocked = key.needsApproval && !trustedSource && source.trustProblem != nil
        if broken { tone = .danger }
        let down = sheet == nil && (pressed.map(rect.contains) ?? false) && !broken
        let cap: DeskKit.CapState = down ? .pressed : (lit || broken ? .lit : .idle)
        var face = DeskKit.keycap(canvas, context, rect, state: cap, tone: broken ? .danger : tone)
        let ink = dimmed && cap == .idle ? theme.textDim : DeskKit.ink(cap, tone: tone, theme)
        let iconTone: HUD.Tone = cap == .pressed ? .dim : tone
        let note = message == nil && !broken && reading?.error == nil ? reading?.note : nil
        let label = (reading?.label ?? key.label).uppercased()
        let iconName = (resultIcon ?? (broken ? "failed" : ((lit ? key.iconLit : nil) ?? reading?.icon ?? key.icon)))
            .flatMap { HUD.iconNames.contains($0) ? $0 : nil }

        // Corner tags in the top-right of the face: NEW (needs approval), HOLD.
        let tag: (String, HUD.Tone)? = blocked ? ("LOCKED", .danger) : pendingApproval ? ("NEW", .warn) : (key.confirm == .hold ? ("HOLD", .dim) : nil)
        if let tag, face.w > 40 {
            let font = fonts.tiny
            canvas.text(tag.0, at: Point(face.maxX - 2, face.y + 1), font: font, tag.1 == .dim ? theme.textDim : tag.1.color(theme), align: .right)
        }

        let labelFont = face.w >= 70 ? fonts.labelBold : fonts.labelSmall
        if let message, face.h >= 40 {
            // A result: icon, then the message in place of the label.
            HUD.icon(canvas, context, iconName ?? "done", center: Point(face.midX, face.y + 13), size: 24, tone: tone)
            let lines = CockpitStyle.wrap(message, font: fonts.tiny, width: face.w, maxLines: 2)
            for (i, line) in lines.enumerated() {
                // The tiny font has no ellipsis glyph.
                canvas.text(line.uppercased().replacingOccurrences(of: "…", with: ".."), at: Point(face.midX, face.y + 29 + i * 9), font: fonts.tiny, ink, align: .center, maxWidth: face.w)
            }
        } else if let value = reading?.value, !broken {
            // A live value: small icon top-left, the value big, the label below.
            if let iconName { HUD.icon(canvas, context, iconName, at: Point(face.x, face.y), size: 16, tone: iconTone) }
            // A unit rides small after the value, on its baseline.
            let unit = reading?.unit
            let unitFont = fonts.labelSmall
            let unitWidth = unit.map { unitFont.width(of: $0) + 2 } ?? 0
            let valueFont = [fonts.heading, fonts.labelBold, fonts.small].first { $0.width(of: value) + unitWidth <= face.w } ?? fonts.small
            let labelY = face.maxY - labelFont.lineHeight + 2
            let valueY = face.y + 14 + (labelY - face.y - 14 - valueFont.lineHeight) / 2
            let valueInk = cap == .pressed ? ink : (dimmed ? theme.textDim : (lit ? tone.color(theme) : theme.text))
            if let unit, valueFont.width(of: value) + unitWidth <= face.w {
                let width = valueFont.width(of: value) + unitWidth
                let x = face.midX - width / 2
                canvas.text(value, at: Point(x, valueY), font: valueFont, valueInk)
                canvas.text(unit, at: Point(x + width - unitWidth + 2, valueY + valueFont.lineHeight - unitFont.lineHeight - 1), font: unitFont, cap == .pressed ? ink : theme.textDim)
            } else {
                canvas.text(value, at: Point(face.midX, valueY), font: valueFont, valueInk, align: .center, maxWidth: face.w)
            }
            canvas.text(label, at: Point(face.midX, labelY), font: fonts.tiny, cap == .pressed ? ink : theme.textDim, align: .center, maxWidth: face.w)
            // A note takes the corner the tags use, when no tag is there.
            if let note, tag == nil, face.w > 40 {
                canvas.text(note.uppercased(), at: Point(face.maxX - 2, face.y + 1), font: fonts.tiny, cap == .pressed ? ink : theme.textDim, align: .right, maxWidth: face.w - 18)
            }
        } else {
            // Icon above the label, centred as a pair.
            let iconSize = face.h >= 44 ? 24 : 16
            let gap = 3
            // A name too long for the key in its usual type goes down a size
            // before it is cut short (an entity's name is whatever the home calls it).
            let nameFont = [labelFont, fonts.labelSmall, fonts.small, fonts.tiny].first { $0.width(of: label) <= face.w + 4 } ?? fonts.tiny
            let total = (iconName == nil ? 0 : iconSize + gap) + nameFont.lineHeight - 3
            // A note or a failed reading takes a line under the name: the pair moves up to make room.
            let under = (note != nil || (reading?.error != nil && message == nil)) && face.h >= 44
            var y = face.midY - total / 2 - (under ? 4 : 0)
            if let iconName {
                HUD.icon(canvas, context, iconName, at: Point(face.midX - iconSize / 2, y), size: iconSize, tone: iconTone)
                y += iconSize + gap
            }
            canvas.text(label, at: Point(face.midX, y - 2), font: nameFont, ink, align: .center, maxWidth: face.w + 4)
            if let note {
                let noteY = min(face.maxY - 6, y - 2 + nameFont.lineHeight + 2)
                canvas.text(note.uppercased(), at: Point(face.midX, noteY), font: fonts.tiny, cap == .pressed ? ink : (lit ? ink : theme.textDim), align: .center, maxWidth: face.w)
            }
        }
        if status.isRunning {
            face = face.inset(dx: -2, dy: 0)
            DeskKit.sweep(canvas, context, face.offset(0, 3), tone: .accent)
        }
        if let error = reading?.error, message == nil, !broken {
            canvas.text(error.uppercased(), at: Point(face.midX, face.maxY - 6), font: fonts.tiny, theme.warn, align: .center, maxWidth: face.w)
        }
    }

    // MARK: Banner

    private func show(_ text: String, tone: HUD.Tone, icon: String, duration: Double = 3) {
        banner = Banner(text: text, tone: tone, icon: icon, shownAt: nil, duration: duration)
    }

    private func announceProblems() {
        let summary = source.error ?? (document.warnings.isEmpty ? nil : "\(document.warnings.count) problem(s) in deck.json")
        guard summary != shownErrors else { return }
        shownErrors = summary
        if let summary { show(summary.prefix(1).uppercased() + summary.dropFirst() + ". Tap the title.", tone: .warn, icon: "needs-you", duration: 5) }
    }

    private func drawBanner(_ canvas: Canvas, _ context: RenderContext) {
        guard var b = banner else {
            // A failed key also explains itself up here.
            return
        }
        if b.shownAt == nil {
            b.shownAt = context.time
            banner = b
        }
        if let shown = b.shownAt, context.time - shown > b.duration {
            banner = nil
            return
        }
        HUD.toast(canvas, context, DeckScreen.bannerRect, text: b.text, icon: b.icon, tone: b.tone)
    }

    static let bannerRect = Rect(6, 26, 308, 32)

    // MARK: Sheets

    private func drawSheet(_ canvas: Canvas, _ context: RenderContext, _ sheet: Sheet) {
        let theme = context.theme
        let fonts = context.fonts
        switch sheet {
        case .approve(let key, _, _, let side):
            var body = HUD.sheet(canvas, context, Rect(6, 24, 308, 212), title: "New key: \(key.label)", tone: .warn)
            let bar = body.sliceBottom(46)
            canvas.text("RUNS AS YOU. ASKS AGAIN IF IT CHANGES.", at: Point(body.x, body.y), font: fonts.tiny, theme.textDim, maxWidth: body.w)
            let box = Rect(body.x, body.y + 12, body.w, body.h - 16)
            canvas.fill(box, theme.background)
            canvas.fill(Rect(box.x, box.y, 2, box.h), theme.warn.faded(0.8))
            // Every line of what the key does is shown before Allow works:
            // a long command pages (tap the text), and Allow waits for the last page.
            let lines = key.fingerprint.split(separator: "\n", omittingEmptySubsequences: false).dropFirst()
                .flatMap { CockpitStyle.wrap(String($0), font: fonts.small, width: box.w - 12, maxLines: 200) }
            let fit = max(2, (box.h - 6) / 12)
            let paged = lines.count > fit
            let perPage = paged ? fit - 1 : fit
            let pageCount = max(1, (lines.count + perPage - 1) / perPage)
            if approvePage >= pageCount { approvePage = 0 }
            let page = approvePage
            for (i, line) in lines.dropFirst(page * perPage).prefix(perPage).enumerated() {
                canvas.text(line, at: Point(box.x + 8, box.y + 4 + i * 12), font: fonts.small, theme.text, maxWidth: box.w - 12)
            }
            if paged {
                let more = page < pageCount - 1 ? "TAP FOR MORE  \(page + 1)/\(pageCount)" : "END  \(page + 1)/\(pageCount)"
                canvas.text(more, at: Point(box.maxX - 4, box.maxY - 10), font: fonts.tiny, theme.warn, align: .right)
            }
            approveSeenAll = approveSeenAll || page == pageCount - 1
            approveBox = paged ? box : nil
            let cancel = CockpitStyle.BarButton(id: "cancel", label: "Cancel", tone: .dim)
            let go = CockpitStyle.BarButton(id: "allow", label: "Allow", tone: .warn, enabled: approveSeenAll)
            sheetHits = CockpitStyle.actionBar(canvas, context, bar, side == 0 ? [cancel, go] : [go, cancel], pressed: pressed)
            if !approveSeenAll { sheetHits["allow"] = nil }
        case .confirm(let key, _, let action, let side):
            var body = HUD.sheet(canvas, context, Rect(10, 34, 300, 190), title: "\(key.label)?", tone: key.tone)
            let bar = body.sliceBottom(46)
            if let icon = key.icon { HUD.icon(canvas, context, icon, at: Point(body.x, body.y + 2), size: 24, tone: key.tone) }
            canvas.paragraph(action.summary, in: Rect(body.x + 32, body.y, body.w - 32, body.h - 6), font: fonts.small, theme.text, maxLines: 5)
            sheetHits = actionBar(canvas, context, bar, primary: ("run", action.kindLabel == "agent" ? "Launch" : "Do it", key.tone), side: side)
        case .problems(let list):
            var body = HUD.sheet(canvas, context, Rect(6, 24, 308, 212), title: "deck.json", tone: .warn)
            let bar = body.sliceBottom(46)
            var y = body.y
            for item in list.prefix(6) {
                let n = canvas.paragraph("· " + item, in: Rect(body.x, y, body.w, 24), font: fonts.small, theme.text, maxLines: 2)
                y += n * 12 + 3
                if y > bar.y - 14 { break }
            }
            sheetHits = CockpitStyle.actionBar(canvas, context, bar, [.init(id: "cancel", label: "OK", tone: .dim)], pressed: pressed)
        }
    }

    /// Cancel and the primary button, with the primary on the side away
    /// from the key that opened the sheet, so a double tap cannot confirm.
    private func actionBar(_ canvas: Canvas, _ context: RenderContext, _ bar: Rect, primary: (String, String, HUD.Tone), side: Int) -> [String: Rect] {
        let cancel = CockpitStyle.BarButton(id: "cancel", label: "Cancel", tone: .dim)
        let go = CockpitStyle.BarButton(id: primary.0, label: primary.1, tone: primary.2)
        return CockpitStyle.actionBar(canvas, context, bar, side == 0 ? [cancel, go] : [go, cancel], pressed: pressed)
    }

    // MARK: Input

    public func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        time = context.time
        if let sheet { return handleSheet(sheet, gesture) }
        let page = pages[min(pageIndex, pages.count - 1)]
        switch gesture {
        case .swipe(.up, _):
            guard pageIndex < pages.count - 1 else { return false }
            pageIndex += 1
            return true
        case .swipe(.down, _):
            guard pageIndex > 0 else { return false }
            pageIndex -= 1
            return true
        case .tap(let p) where p.y < 24:
            let problems = (source.error.map { [$0] } ?? []) + document.warnings
            if !problems.isEmpty { sheet = .problems(problems) }
            return !problems.isEmpty
        case .tap(let p):
            if banner != nil, DeckScreen.bannerRect.contains(p) {
                banner = nil
                return true
            }
            guard let (key, slot) = keyAt(p, page) else { return false }
            press(key, slot: slot, long: false, at: p)
            return true
        case .longPress(let p):
            guard let (key, slot) = keyAt(p, page) else { return false }
            press(key, slot: slot, long: true, at: p)
            return true
        default:
            return false
        }
    }

    private func keyAt(_ p: Point, _ page: DeckPage) -> (DeckKey, Int)? {
        guard let hit = hits.first(where: { $0.rect.contains(p) }), hit.slot < page.keys.count, let key = page.keys[hit.slot] else { return nil }
        return (key, hit.slot)
    }

    /// What a tap (or long press) on a key does.
    func press(_ key: DeckKey, slot: Int, long: Bool, at point: Point) {
        let id = DeckScreen.keyID(page: pageIndex, slot: slot, key)
        let side = point.x < 160 ? 0 : 1
        if let problem = key.problem {
            show("\(key.label): \(problem)", tone: .danger, icon: "failed", duration: 5)
            return
        }
        var action = key.action
        if long {
            if let hold = key.hold { action = hold } else if key.confirm != .hold && key.action == nil { action = nil }
        } else if key.confirm == .hold, key.action != nil {
            show("Long-press \(key.label) to run it", tone: .accent, icon: "more", duration: 2)
            return
        }
        if key.needsApproval, !trustedSource {
            if let problem = source.trustProblem {
                show(problem.prefix(1).uppercased() + problem.dropFirst(), tone: .danger, icon: "lock", duration: 5)
                return
            }
            if !services.approvals.isApproved(key) {
                sheet = .approve(key, id: id, action: action, side: side)
                return
            }
        }
        guard let action else {
            // A state-only key: look again now.
            runtime.preset(id, DeckKeyStatus(phase: .idle, reading: runtime.status(id).reading))
            runtime.poll([(id, key)], allowed: { _ in self.allowed(key) })
            return
        }
        if key.confirm == .sheet, !long || key.hold == nil {
            sheet = .confirm(key, id: id, action: action, side: side)
            return
        }
        fire(action, key: key, id: id)
    }

    private func fire(_ action: DeckAction, key: DeckKey, id: String) {
        switch action {
        case .deck(let target):
            showDeckPage(target)
        default:
            runtime.perform(action, key: key, id: id)
        }
    }

    private func handleSheet(_ sheet: Sheet, _ gesture: Gesture) -> Bool {
        guard case .tap(let p) = gesture else { return false }
        if let box = approveBox, box.contains(p) {
            approvePage += 1
            return true
        }
        guard let id = sheetHits.first(where: { $0.value.contains(p) })?.key else { return false }
        self.sheet = nil
        switch (id, sheet) {
        case ("allow", .approve(let key, let keyID, let action, _)):
            services.approvals.approve(key)
            if let action { fire(action, key: key, id: keyID) }
        case ("run", .confirm(let key, let keyID, let action, _)):
            fire(action, key: key, id: keyID)
        default:
            break
        }
        return true
    }

    /// Shows a deck page by name (case-insensitive) or 1-based number.
    func showDeckPage(_ target: String) {
        if let n = Int(target), pages.indices.contains(n - 1) {
            pageIndex = n - 1
        } else if let i = pages.firstIndex(where: { $0.name.lowercased() == target.lowercased() }) {
            pageIndex = i
        } else {
            show("No deck page \(target)", tone: .warn, icon: "needs-you")
        }
    }

    // MARK: Gallery

    /// Shows a page and a sheet without touching anything (gallery, tests).
    func stage(page: Int = 0, sheet: Sheet? = nil, pressed: Point? = nil, banner: (String, HUD.Tone, String)? = nil) {
        source.refresh(at: 0)
        pageIndex = page
        self.sheet = sheet
        self.pressed = pressed
        if let banner { self.banner = Banner(text: banner.0, tone: banner.1, icon: banner.2, shownAt: nil, duration: 1e9) }
        shownErrors = source.error ?? (document.warnings.isEmpty ? nil : "\(document.warnings.count) problem(s) in deck.json")
    }
}
