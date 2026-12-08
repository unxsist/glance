import Foundation
import GlanceCockpit
import GlanceCore

/// What the pet needs from outside the cockpit. The engine sets these
/// before it builds pages.
public enum PetServices {
    private static let lock = NSLock()
    private static var window: (start: Int, end: Int) = (22 * 60, 7 * 60)
    private static var host: String?

    /// The night window of the configuration, in minutes after local
    /// midnight (it may wrap past midnight). The pet sleeps in it unless an
    /// agent keeps it up. Equal start and end: no night.
    public static var night: (start: Int, end: Int) {
        get { lock.locked { window } }
        set { lock.locked { window = newValue } }
    }

    /// The computer's host name, which the pet's name is derived from.
    public static var hostName: String {
        get { lock.locked { host } ?? ProcessInfo.processInfo.hostName }
        set { lock.locked { host = newValue } }
    }

    /// Whether `date` falls in the night window, on this computer's clock.
    public static func isNight(_ date: Date, calendar: Calendar = .current) -> Bool {
        let (start, end) = night
        guard start != end else { return false }
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let minute = (parts.hour ?? 12) * 60 + (parts.minute ?? 0)
        return start < end ? (minute >= start && minute < end) : (minute >= start || minute < end)
    }
}

/// The pet (id `pet`): a small character that is the face of the agents.
/// It works when they work, sleeps when they are quiet, and when one waits
/// for the user it makes itself impossible to miss; a tap then opens that
/// request, with the same Allow and Deny the cockpit has.
///
/// The requests open inside this page (a stack of panes, as in the
/// cockpit), so the pet also works on a board that has no cockpit page.
public final class PetScreen: Screen {
    public let id = "pet"
    public let title = "PET"
    let nav: CockpitNavigator
    let pane: PetPane
    public let tracker: PetTracker
    private var observation: CockpitObservation?

    /// - Parameters:
    ///   - settings: where the pet's level and counts are kept.
    ///   - host: the computer's host name; the pet's name comes from it.
    ///   - night: whether a moment falls in the night window.
    public convenience init(
        store: CockpitStore, settings: PageSettings, host: String = PetServices.hostName,
        night: @escaping (Date) -> Bool = { PetServices.isNight($0) }, timeZone: TimeZone = .current,
        openURL: ((URL) -> Void)? = nil
    ) {
        self.init(store: store, settings: settings, host: host, night: night, timeZone: timeZone, openURL: openURL,
                  config: CockpitConfigSource.standard())
    }

    init(
        store: CockpitStore, settings: PageSettings, host: String, night: @escaping (Date) -> Bool, timeZone: TimeZone,
        openURL: ((URL) -> Void)?, config: CockpitConfigSource
    ) {
        nav = CockpitNavigator(store: store, openURL: openURL, config: config)
        let tracker = PetTracker(settings: settings, timeZone: timeZone)
        self.tracker = tracker
        pane = PetPane(nav: nav, identity: PetIdentity.derive(host: host), tracker: tracker, night: night, timeZone: timeZone)
        nav.setRoot(pane)
        // Count finished runs, tokens and answers also while another page
        // is on the screen.
        tracker.observe(store.state, now: store.now)
        observation = store.observe { [weak store] state in
            tracker.observe(state, now: store?.now ?? state.now)
        }
    }

    public convenience init(environment: ScreenEnvironment) {
        self.init(store: environment.cockpit, settings: ExtrasServices.settings, openURL: environment.openURL)
    }

    public var framesPerSecond: Int { nav.framesPerSecond }

    public func draw(_ canvas: Canvas, _ context: RenderContext) { nav.draw(canvas, context) }

    public func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool { nav.handle(gesture, context) }

    public func setPressed(_ point: Point?) { nav.pressed = point }

    /// The mood drawn last.
    public var mood: PetMood? { pane.mood }
    /// True while a request or a session is open over the pet.
    public var isShowingRequest: Bool { nav.stack.count > 1 }
    /// True while a permission request or question is open.
    public var isAnswering: Bool { nav.top is PermissionPane || nav.top is QuestionPane }
    public var isShowingCard: Bool { pane.card }
}

/// The pet's own pane: the stage it stands on, three counters and the line
/// that says what is behind its mood.
final class PetPane: CockpitPane {
    let identity: PetIdentity
    let tracker: PetTracker
    let night: (Date) -> Bool
    let timeZone: TimeZone

    private(set) var mood: PetMood?
    /// The long-press card is open.
    var card = false
    /// Seconds added to the animation clock (gallery stills pick a telling frame).
    var phase = 0.0

    /// What the running timeline belongs to: a new one starts when it changes.
    private struct Beat: Equatable {
        var state: PetState
        var step: Int
    }
    private var beat: Beat?
    private var before: PetState?
    private var since = 0.0

    static let stage = Rect(4, 25, 198, 150)
    static let lineBox = Rect(4, 178, 312, 55)
    static let counters = [Rect(206, 25, 110, 48), Rect(206, 76, 110, 48), Rect(206, 127, 110, 48)]
    /// Between the pet's boots.
    static let feet = Point(stage.midX, stage.maxY - 17)

    init(nav: CockpitNavigator, identity: PetIdentity, tracker: PetTracker, night: @escaping (Date) -> Bool, timeZone: TimeZone) {
        self.identity = identity
        self.tracker = tracker
        self.night = night
        self.timeZone = timeZone
        super.init(nav: nav)
    }

    override func framesPerSecond(_ state: CockpitState) -> Int {
        PetAnimation.rate(mood?.state ?? .idle)
    }

    private static func beat(_ mood: PetMood) -> Beat {
        switch mood.state {
        // The slate is the same for one agent and for two; only three or
        // more change the picture.
        case .busy: return Beat(state: .busy, step: mood.intensity >= 2 ? 1 : 0)
        case .attention, .dizzy, .heart: return Beat(state: mood.state, step: mood.intensity)
        default: return Beat(state: mood.state, step: 0)
        }
    }

    /// The mood at `date`, folding the newest state into the memory first.
    func evaluate(_ state: CockpitState, at date: Date) -> PetMood {
        tracker.observe(state, now: date)
        return PetMood.evaluate(state, now: date, night: night(date), memory: tracker.memory(at: date), timeZone: timeZone)
    }

    // MARK: Drawing

    override func draw(_ canvas: Canvas, _ context: RenderContext, _ state: CockpitState) {
        let mood = evaluate(state, at: context.date)
        self.mood = mood
        let now = PetPane.beat(mood)
        if beat == nil {
            // First frame: straight into the timeline, no entrance.
            since = 0
        } else if now != beat {
            before = beat?.state
            since = context.time
            phase = 0
        }
        beat = now
        let t = context.time - since + phase
        var pose = PetAnimation.pose(from: before, to: mood.state, intensity: mood.intensity, at: t)
        // Under a finger it ducks.
        if let pressed = nav.pressed, PetPane.stage.contains(pressed), !card {
            pose.dy += 2
            if pose.sprite == "idle" { pose.sprite = "blink" }
        }

        let theme = context.theme
        let fonts = context.fonts
        let alert = mood.state == .attention
        let tone = PetPane.tone(mood)

        HUD.background(canvas, context)
        HUD.header(canvas, context, title: identity.name, trailing: "LV \(PetIdentity.level(tokens: tracker.fed)) · UNIT \(identity.unit)")

        // The stage.
        let stage = PetPane.stage
        let inner = HUD.panel(canvas, context, stage, tone: alert ? .warn : .accent, highlighted: alert)
        if pose.flash {
            // A knock lights the whole glass for one frame: flat colour, so
            // it costs little to send.
            canvas.fill(inner.inset(dx: -2, dy: -1), theme.warn.mixed(with: theme.background, 0.62))
        }
        HUD.badge(canvas, context, at: Point(inner.x, inner.y), text: mood.state.label, tone: tone)
        if alert {
            canvas.text("TAP TO ANSWER", at: Point(inner.maxX, inner.y + 2), font: fonts.tiny, theme.warn, align: .right)
        }
        // The ground it stands on shows how far the level has come.
        let feet = PetPane.feet
        HUD.bar(canvas, context, Rect(feet.x - 56, feet.y + 3, 112, 3), value: PetIdentity.progress(tokens: tracker.fed), tone: alert ? .warn : .accent, segments: 16)
        drawPet(canvas, context, pose, tone: tone, feet: feet)

        // Counters.
        let counts = mood.counters
        counter(canvas, context, PetPane.counters[0], icon: "needs-you", count: counts.needsYou, label: "needs you", tone: .warn, lit: counts.needsYou > 0)
        counter(canvas, context, PetPane.counters[1], icon: "running", count: counts.running, label: "running", tone: .ok, lit: counts.running > 0)
        counter(canvas, context, PetPane.counters[2], icon: "done", count: counts.doneToday, label: "done today", tone: .accent, lit: counts.doneToday > 0)

        // The line.
        let box = HUD.panel(canvas, context, PetPane.lineBox, tone: alert ? .warn : .accent, highlighted: alert)
        let font = fonts.label
        let lines = CockpitStyle.wrap(mood.line, font: font, width: box.w - 4, maxLines: 2)
        let top = box.midY - lines.count * font.lineHeight / 2
        for (i, line) in lines.enumerated() {
            canvas.text(line, at: Point(box.x + 2, top + i * font.lineHeight), font: font, alert ? theme.text : (mood.state == .sleep ? theme.textDim : theme.text))
        }

        if card { drawCard(canvas, context, mood) }
    }

    static func tone(_ mood: PetMood) -> HUD.Tone {
        switch mood.state {
        case .attention: return .warn
        case .dizzy: return mood.intensity >= 1 ? .danger : .warn
        case .sleep: return .dim
        case .celebrate: return .ok
        default: return .accent
        }
    }

    private func drawPet(_ canvas: Canvas, _ context: RenderContext, _ pose: PetPose, tone: HUD.Tone, feet: Point) {
        let theme = context.theme
        if let sprite = HUD.art(context, "pet-\(pose.sprite)") {
            // Every sprite has the middle of the boots at the same place:
            // the centre of its bottom edge, two pixels up.
            let origin = Point(feet.x - sprite.width / 2 + pose.dx, feet.y - (sprite.height - 2) + pose.dy)
            canvas.draw(sprite, at: origin, ramp: PetPane.ramp(tone, theme))
        } else {
            // No painted pet in this assets folder: a portrait stands in,
            // and says so.
            HUD.avatar(canvas, context, id: identity.name, Rect(feet.x - 44, feet.y - 92 + pose.dy, 88, 88), tone: tone)
            canvas.text("PLACEHOLDER", at: Point(feet.x, feet.y - 2), font: context.fonts.tiny, theme.textDim, align: .center)
        }
        for effect in pose.effects {
            guard let mark = HUD.art(context, effect.art) else { continue }
            let at = Point(feet.x + effect.x - mark.width / 2, feet.y - effect.y - mark.height / 2)
            // The knock burst is white-hot, so it shows on the fist it sits on.
            let color = effect.art == "pet-fx-burst-16" ? theme.text : PetPane.effectTone(effect.art, tone).color(theme)
            canvas.draw(mark, at: at, ramp: Ramp.glyph(color, theme: theme), opacity: effect.opacity)
        }
    }

    /// The pet's own ramp: like the theme's, but the darkest painted greys
    /// stay a step above the panel they stand on, so the figure keeps its
    /// outline.
    static func ramp(_ tone: HUD.Tone, _ theme: Theme) -> Ramp {
        let color = tone.color(theme)
        return Ramp([
            theme.background,
            theme.edge.mixed(with: color, 0.12),
            theme.edge.mixed(with: color, 0.42),
            color.mixed(with: theme.background, 0.3),
            color,
            color.mixed(with: .white, 0.75),
        ])
    }

    static func effectTone(_ art: String, _ tone: HUD.Tone) -> HUD.Tone {
        switch art {
        case "pet-fx-heart-16": return .accent2
        case "pet-fx-snore-16": return .dim
        default: return tone
        }
    }

    private func counter(_ canvas: Canvas, _ context: RenderContext, _ rect: Rect, icon: String, count: Int, label: String, tone: HUD.Tone, lit: Bool) {
        let theme = context.theme
        let fonts = context.fonts
        let shown: HUD.Tone = lit ? tone : .dim
        let inner = HUD.frame(canvas, context, "row", rect, tone: lit ? tone : .accent) ?? {
            canvas.fillChamfered(rect, cut: 5, theme.panel, corners: [.topLeft, .bottomRight])
            canvas.strokeChamfered(rect, cut: 5, theme.edge, corners: [.topLeft, .bottomRight])
            return rect.inset(dx: 8, dy: 4)
        }()
        HUD.icon(canvas, context, icon, at: Point(inner.x + 2, inner.midY - 12), size: 24, tone: shown)
        let font = fonts.display
        let text = count > 99 ? "99+" : String(count)
        canvas.text(text, at: Point(inner.maxX - 2, inner.y + 1), font: font, lit ? theme.text : theme.textDim, align: .right)
        canvas.text(label.uppercased(), at: Point(inner.maxX - 2, inner.maxY - 9), font: fonts.tiny, shown.color(theme), align: .right)
    }

    private func drawCard(_ canvas: Canvas, _ context: RenderContext, _ mood: PetMood) {
        let theme = context.theme
        let fonts = context.fonts
        var body = HUD.sheet(canvas, context, Rect(14, 28, 292, 196), title: identity.name)
        let left = body.sliceLeft(104)
        if let sprite = HUD.art(context, "pet-salute") {
            canvas.draw(sprite, at: Point(left.midX - sprite.width / 2 - 4, left.y + 4), ramp: PetPane.ramp(.accent, theme))
        } else {
            HUD.avatar(canvas, context, id: identity.name, Rect(left.x, left.y + 10, 88, 88))
        }
        let fed = tracker.fed
        let level = PetIdentity.level(tokens: fed)
        canvas.text("UNIT \(identity.unit)", at: Point(body.x, body.y), font: fonts.tiny, theme.textDim)
        HUD.readout(canvas, context, at: Point(body.x, body.y + 12), value: "\(level)", label: "level", size: .small)
        let next = PetIdentity.threshold(level: level + 1)
        canvas.text("NEXT AT \(Format.tokens(Double(next)).uppercased())", at: Point(body.maxX, body.y + 28), font: fonts.tiny, theme.textDim, align: .right)
        HUD.bar(canvas, context, Rect(body.x, body.y + 52, body.w, 6), value: PetIdentity.progress(tokens: fed), segments: 24)
        let rows: [(String, String)] = [
            ("tokens fed", Format.tokens(Double(fed)).uppercased()),
            ("requests answered", "\(tracker.answered)"),
            ("done today", "\(mood.counters.doneToday)"),
        ]
        for (i, row) in rows.enumerated() {
            let y = body.y + 68 + i * 20
            canvas.text(row.0.uppercased(), at: Point(body.x, y + 4), font: fonts.tiny, theme.textDim)
            canvas.text(row.1, at: Point(body.maxX, y), font: fonts.labelBold, theme.text, align: .right)
        }
        canvas.text("TAP TO CLOSE", at: Point(body.maxX - 8, body.maxY - 14), font: fonts.tiny, theme.accent, align: .right)
    }

    // MARK: Touch

    override func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        if card {
            // Any touch closes the card.
            if case .swipe(let direction, _) = gesture, direction == .left || direction == .right { return false }
            card = false
            return true
        }
        switch gesture {
        case .tap(let point):
            let state = nav.store.state
            let mood = evaluate(state, at: context.date)
            // Something waits: wherever the tap lands, it leads there.
            if let target = mood.target {
                open(target)
                return true
            }
            // The running counter opens the session that leads the line.
            if PetPane.counters[1].contains(point), let lead = state.orderedSessions.first(where: \.isRunning) {
                nav.push(SessionDetailPane(nav: nav, ref: lead.ref))
                return true
            }
            tracker.pet(at: context.date)
            return true
        case .longPress:
            card = true
            return true
        case .swipe:
            return false
        }
    }

    /// Opens what waits: the request with its answers, or the session that
    /// waits in its terminal.
    func open(_ target: PetTarget) {
        switch target {
        case .request(let item):
            tracker.opened(item.id)
            nav.push(nav.pane(for: item))
        case .session(let ref):
            nav.push(SessionDetailPane(nav: nav, ref: ref))
        }
    }
}
