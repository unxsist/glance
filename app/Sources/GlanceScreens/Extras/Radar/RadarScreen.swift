import Foundation
import GlanceCockpit
import GlanceCore

/// One session placed on the radar.
public struct RadarContact: Equatable {
    public var ref: SessionRef
    public var name: String
    public var status: SessionStatus
    public var activity: String
    public var cost: Double
    /// Clockwise from north, stable per session.
    public var bearing: Double
    /// 0 at the centre (active now) to 1 at the rim (quiet for an hour).
    public var range: Double
    public var children: Int

    /// Distance from the centre for a session last active `age` seconds
    /// ago: logarithmic, so the last minutes get most of the scope.
    public static func range(age: TimeInterval) -> Double {
        let a = max(0, age)
        return min(1, log(1 + a / 15) / log(1 + 3600 / 15))
    }

    /// A stable bearing for an id (FNV-1a), so contacts do not jump around.
    public static func bearing(for id: String) -> Double {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in id.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return Double(hash % 3600) / 10
    }

    /// Top-level sessions as contacts; running and waiting ones sit at the
    /// centre whatever their last event.
    public static func contacts(_ state: CockpitState) -> [RadarContact] {
        state.rootSessions.map { session in
            let s = state.rollup(session)
            let age = s.status.isActive || s.needsYou ? 0 : state.now.timeIntervalSince(s.updatedAt)
            // Live sessions share the inner zone, spread a little by id so
            // they do not stack; the rest sit at their quiet time.
            let jitter = bearing(for: s.ref.id + "~") / 360 * 0.1
            let r = s.needsYou ? 0.26 + jitter : (s.status.isActive ? 0.16 + jitter : 0.18 + 0.82 * range(age: age))
            return RadarContact(
                ref: s.ref, name: s.displayTitle, status: s.status, activity: s.activityLine,
                cost: s.cost + state.children(of: s.ref).reduce(0) { $0 + $1.cost },
                bearing: bearing(for: s.ref.description), range: r,
                children: state.children(of: s.ref).count
            )
        }
    }
}

/// Agent radar: every session is a blip. Bearing is fixed per session,
/// distance is how long ago it last did something, colour is its state.
/// A sweep circles the scope and lights blips as it passes. Tap a blip
/// (or anywhere to step through them) to read it out on the side.
public final class RadarScreen: Screen {
    public let id = "radar"
    public let title = "RADAR"
    public let framesPerSecond = 8

    private let cockpit: CockpitStore
    public private(set) var selected: SessionRef?
    private var lastContacts: [RadarContact] = []
    static let center = Point(108, 131)
    static let radius = 97.0
    static let sweepPeriod = 4.0

    public init(cockpit: CockpitStore) {
        self.cockpit = cockpit
    }

    static func position(_ c: RadarContact) -> Point {
        XKit.polar(center, radius * c.range, degrees: c.bearing)
    }

    public func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        guard case .tap(let p) = gesture else { return false }
        let contacts = lastContacts
        guard !contacts.isEmpty else { return false }
        // Nearest blip within reach of a fingertip, else the next one.
        let near = contacts.map { c -> (RadarContact, Int) in
            let q = RadarScreen.position(c)
            return (c, (q.x - p.x) * (q.x - p.x) + (q.y - p.y) * (q.y - p.y))
        }.min { $0.1 < $1.1 }
        if let near, near.1 <= 22 * 22 {
            selected = near.0.ref
        } else {
            let i = contacts.firstIndex { $0.ref == selected } ?? -1
            selected = contacts[(i + 1) % contacts.count].ref
        }
        return true
    }

    static func tone(_ status: SessionStatus) -> HUD.Tone {
        switch status {
        case .needsYou: return .warn
        case .running: return .ok
        case .retrying: return .warn
        case .failed: return .danger
        case .done: return .accent
        default: return .dim
        }
    }

    public func draw(_ canvas: Canvas, _ context: RenderContext) {
        let theme = context.theme
        let fonts = context.fonts
        let state = cockpit.state
        let contacts = RadarContact.contacts(state)
        lastContacts = contacts
        if selected == nil || !contacts.contains(where: { $0.ref == selected }) {
            selected = (contacts.first { $0.status == .needsYou } ?? contacts.first { $0.status.isActive } ?? contacts.first)?.ref
        }

        HUD.background(canvas, context)
        let live = state.hosts.filter { $0.connection.isLive }.count
        HUD.header(canvas, context, title: "Radar", trailing: "\(contacts.count) CONTACTS · \(live)/\(state.hosts.count) HOSTS")

        let c = RadarScreen.center, r = RadarScreen.radius
        // Scope: range rings at 1 min, 10 min and 1 h, crosshair, bezel ticks.
        canvas.fillCircle(center: c, radius: r, theme.panel)
        for (minutes, label) in [(1.0, "1M"), (10.0, "10M"), (60.0, "1H")] {
            let rr = r * (0.18 + 0.82 * RadarContact.range(age: minutes * 60))
            canvas.ring(center: c, radius: rr, thickness: 1, startDegrees: 0, endDegrees: 360, theme.edge)
            canvas.text(label, at: Point(c.x + 3, c.y - Int(rr) + 1), font: fonts.tiny, theme.textDim)
        }
        canvas.fill(Rect(c.x - Int(r), c.y, 2 * Int(r), 1), theme.edge.faded(0.6))
        canvas.fill(Rect(c.x, c.y - Int(r), 1, 2 * Int(r)), theme.edge.faded(0.6))
        XKit.ticks(canvas, center: c, radius: r + 4, count: 36, length: 2, major: 3, majorLength: 4, theme.edge, majorColor: theme.textDim)

        // The sweep: a bright line and two fainter echoes behind it, stepped
        // so each frame moves a handful of pixels.
        let sweep = (context.time / RadarScreen.sweepPeriod).truncatingRemainder(dividingBy: 1) * 360
        for (k, fade) in [(2, 0.25), (1, 0.5), (0, 1.0)] {
            let a = sweep - Double(k) * 5
            canvas.line(from: c, to: XKit.polar(c, r - 1, degrees: a), theme.accent.faded(fade), width: k == 0 ? 1.6 : 1)
        }

        // Blips: lit when the sweep has just passed, then settle to a glow
        // in four steps so they change only a few times per turn.
        for contact in contacts {
            let p = RadarScreen.position(contact)
            let tone = RadarScreen.tone(contact.status)
            let color = tone.color(theme)
            var since = (sweep - contact.bearing).truncatingRemainder(dividingBy: 360)
            if since < 0 { since += 360 }
            let level = since < 30 ? 1.0 : (since < 90 ? 0.8 : (since < 180 ? 0.62 : 0.5))
            let size = contact.status == .needsYou ? 4.5 : (contact.status.isActive ? 4.0 : 3.0)
            canvas.fillCircle(center: p, radius: size, color.faded(level))
            if since < 30 { canvas.fillCircle(center: p, radius: size - 1.8, color.mixed(with: .white, 0.6)) }
            if contact.status == .needsYou {
                let on = Int(context.time * 2) % 2 == 0
                canvas.ring(center: p, radius: 8, thickness: 1.5, startDegrees: 0, endDegrees: 360, on ? color : color.faded(0.35))
            }
            if contact.ref == selected {
                XKit.brackets(canvas, Rect(p.x - 9, p.y - 9, 19, 19), theme.text, length: 4)
            }
        }

        // Read-out of the selected contact.
        let side = Rect(214, 28, 102, 206)
        let card = HUD.panel(canvas, context, side, title: "contact", tone: .accent)
        guard let contact = contacts.first(where: { $0.ref == selected }) else {
            canvas.paragraph("No sessions in range. Start an agent and it shows up here.", in: card, font: fonts.small, theme.textDim)
            return
        }
        let tone = RadarScreen.tone(contact.status)
        HUD.avatar(canvas, context, id: contact.ref.id, Rect(card.x, card.y + 1, 40, 40))
        canvas.text(Format.cost(contact.cost), at: Point(card.maxX, card.y + 4), font: fonts.labelBold, theme.text, align: .right)
        if contact.children > 0 {
            canvas.text("+\(contact.children) SUB", at: Point(card.maxX, card.y + 24), font: fonts.tiny, theme.accent2, align: .right)
        }
        HUD.badge(canvas, context, at: Point(card.x, card.y + 45), text: contact.status.label, tone: tone)
        canvas.paragraph(contact.name, in: Rect(card.x, card.y + 61, card.w, 32), font: fonts.body, theme.text, maxLines: 2)
        canvas.paragraph(contact.activity, in: Rect(card.x, card.y + 95, card.w, 50), font: fonts.small, theme.textDim, maxLines: 4)
        let bearing = String(format: "BRG %03d", Int(contact.bearing.rounded()) % 360)
        let host = contact.ref.host.uppercased()
        canvas.text(bearing, at: Point(card.x, card.maxY - 20), font: fonts.tiny, theme.textDim)
        canvas.text(host, at: Point(card.x, card.maxY - 10), font: fonts.tiny, theme.accent, maxWidth: card.w)
    }
}
