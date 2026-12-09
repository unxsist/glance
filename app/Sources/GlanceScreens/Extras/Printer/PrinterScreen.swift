import Foundation
import GlanceCore

/// A 3D printer at a glance: how far the job is, when it will be done, the
/// temperatures and the filament. Read-only; it shows what a `PrinterSource`
/// knows and sends the printer nothing.
///
/// With several printers the one that needs you or is printing is shown and
/// the others are chips in the header; a tap on a chip (or anywhere in the
/// header) switches, and the choice holds for a few minutes.
public final class PrinterScreen: Screen {
    public let id = "printer"
    public let title = "PRINTER"
    /// The numbers move a few times a minute; once a second is plenty and
    /// an unchanged frame costs nothing on the line.
    public let framesPerSecond = 1

    private let source: PrinterSource
    /// Clock times ("done 16:42") are shown in this zone.
    public var timeZone = TimeZone.current
    private var picked: String?
    private var pickedAt = -Double.infinity
    private var chips: [(rect: Rect, id: String)] = []
    private var shown: String?
    /// A tap's choice is kept this long, then the page follows the busiest printer again.
    static let pickHold = 300.0

    public init(source: PrinterSource) {
        self.source = source
    }

    // MARK: Which printer

    /// How much a printer wants to be the one on the page; lower wins.
    static func rank(_ p: PrinterStatus) -> Int {
        guard p.link == .online || p.link == .silent else { return 9 }
        switch p.phase {
        case .paused: return 0
        case .printing: return 1
        case .preparing: return 2
        case .failed: return 3
        case .finished: return 4
        case .cancelled: return 5
        case .idle: return 6
        case .unknown: return 7
        }
    }

    /// The index of the printer to show: the tapped one while its hold
    /// lasts, else the one with the lowest rank (the first, on a tie).
    static func choose(_ list: [PrinterStatus], picked: String?) -> Int? {
        guard !list.isEmpty else { return nil }
        if let picked, let i = list.firstIndex(where: { $0.id == picked }) { return i }
        return list.indices.min { (rank(list[$0]), $0) < (rank(list[$1]), $1) }
    }

    public func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        guard case .tap(let point) = gesture else { return false }
        let list = source.printers()
        guard list.count > 1 else { return false }
        // Chips are small; the whole band they sit in counts.
        if let chip = chips.first(where: { $0.rect.contains(point) }) {
            picked = chip.id
        } else if point.y < 44, let current = shown, let i = list.firstIndex(where: { $0.id == current }) {
            picked = list[(i + 1) % list.count].id
        } else {
            return false
        }
        pickedAt = context.time
        return true
    }

    // MARK: Drawing

    public func draw(_ canvas: Canvas, _ context: RenderContext) {
        HUD.background(canvas, context)
        let list = source.printers()
        if context.time - pickedAt > PrinterScreen.pickHold || context.time < pickedAt { picked = nil }
        guard let index = PrinterScreen.choose(list, picked: picked) else {
            chips = []
            shown = nil
            HUD.header(canvas, context, title: "Printer")
            drawSetup(canvas, context)
            return
        }
        let p = list[index]
        shown = p.id
        HUD.header(canvas, context, title: String(p.name.prefix(12)))
        drawHeaderExtras(canvas, context, list: list, selected: index)

        let look = Look(p, context)
        // Never heard from: there is no last state to show, only what to do.
        if look.dim, p.updatedAt == nil {
            drawUnheard(canvas, context, p, look)
            return
        }
        drawRing(canvas, context, p, look)
        drawSummary(canvas, context, p, look)
        if let error = p.error, p.link == .online || p.link == .silent {
            drawAlert(canvas, context, p, error, look)
        } else {
            drawHeat(canvas, context, p, look)
            drawFilament(canvas, context, p, look)
        }
    }

    /// The tone and the word for a printer's state.
    struct Look {
        var tone: HUD.Tone
        var word: String
        /// Everything on the page is stale: draw it dim.
        var dim: Bool

        init(_ p: PrinterStatus, _ context: RenderContext) {
            switch p.link {
            case .connecting:
                (tone, word, dim) = (.dim, "Connecting", true)
                return
            case .offline:
                (tone, word, dim) = (.dim, "Offline", true)
                return
            case .silent:
                (tone, word, dim) = (.warn, "No data", true)
                return
            case .online:
                break
            }
            dim = false
            switch p.phase {
            case .unknown: (tone, word) = (.dim, "Unknown")
            case .idle: (tone, word) = (.accent, "Ready")
            case .preparing: (tone, word) = (.accent, "Preparing")
            case .printing: (tone, word) = (.accent, "Printing")
            case .paused: (tone, word) = (.warn, "Paused")
            case .finished: (tone, word) = (.ok, "Done")
            case .failed: (tone, word) = (.danger, "Failed")
            case .cancelled: (tone, word) = (.dim, "Stopped")
            }
        }
    }

    /// State badge on the right of the header and, with several printers,
    /// a chip for each of the others.
    private func drawHeaderExtras(_ canvas: Canvas, _ context: RenderContext, list: [PrinterStatus], selected: Int) {
        chips = []
        let font = context.fonts.tiny
        // The deck's "needs you" marker owns the corner while it shows.
        var right = context.attention > 0 ? canvas.width - 42 : canvas.width - 20
        let look = Look(list[selected], context)
        let word = look.word.uppercased()
        let width = font.width(of: word) + 8
        HUD.badge(canvas, context, at: Point(right - width, 5), text: word, tone: look.tone)
        right -= width + 6
        guard list.count > 1 else { return }
        let titleEnd = 16 + context.fonts.title.width(of: String(list[selected].name.prefix(12)).uppercased()) + 8
        for (i, other) in list.enumerated().reversed() where i != selected {
            let name = String(other.name.prefix(6)).uppercased()
            let w = font.width(of: name) + 14
            guard right - w >= titleEnd else { break }
            let rect = Rect(right - w, 4, w, 14)
            let tone = Look(other, context).tone
            let color = tone.color(context.theme)
            canvas.fillChamfered(rect, cut: 3, context.theme.panel, corners: [.topLeft, .bottomRight])
            canvas.strokeChamfered(rect, cut: 3, color.faded(0.7), corners: [.topLeft, .bottomRight])
            canvas.fillCircle(center: Point(rect.x + 6, rect.midY), radius: 2, color)
            canvas.text(name, at: Point(rect.x + 11, rect.y + 3), font: font, context.theme.text)
            // Generous hit area: the chip's column, down to 44 px.
            chips.append((Rect(rect.x - 3, 0, rect.w + 6, 44), other.id))
            right -= w + 4
        }
    }

    // MARK: Top band: the ring and the summary

    private static let ringCenter = Point(60, 72)
    private static let ringRadius = 40.0

    private func drawRing(_ canvas: Canvas, _ context: RenderContext, _ p: PrinterStatus, _ look: Look) {
        let theme = context.theme
        let fonts = context.fonts
        let center = PrinterScreen.ringCenter
        let color = look.tone.color(theme)
        let showsProgress = !look.dim && [.printing, .paused, .failed, .cancelled, .finished].contains(p.phase) && p.progress != nil
        let value = showsProgress ? (p.progress ?? 0) : 0
        HUD.gauge(canvas, context, center: center, radius: PrinterScreen.ringRadius, value: value, tone: look.tone, thickness: 7)
        let layers: String? = {
            guard let layer = p.layer, let total = p.totalLayers, !look.dim, p.phase != .idle, p.phase != .unknown else { return nil }
            return "\(layer)/\(total)"
        }()
        if showsProgress, p.phase != .finished {
            // Big digits when two fit inside the ring, the next size down for 100.
            let percent = "\(Int(((p.progress ?? 0) * 100).rounded()))"
            let sign = fonts.labelBold
            let room = Int(2 * (PrinterScreen.ringRadius - 3.5)) - 10
            let font = fonts.displayLarge.width(of: percent) + sign.width(of: "%") + 1 <= room ? fonts.displayLarge : fonts.display
            let ink = XKit.digitInk(font)
            let width = font.width(of: percent) + sign.width(of: "%") + 1
            let x = center.x - width / 2
            let y = center.y - ink.top - ink.height / 2 - (layers == nil ? 0 : 6)
            let drawn = canvas.text(percent, at: Point(x, y), font: font, color)
            canvas.text("%", at: Point(x + drawn + 1, y + ink.top), font: sign, theme.textDim)
        } else if p.phase == .finished, !look.dim {
            HUD.icon(canvas, context, "done", center: Point(center.x, center.y - 4), size: 40, tone: look.tone)
        } else if let art = HUD.art(context, "icon-printer-48") {
            canvas.draw(art, in: Rect(center.x - 24, center.y - 26, 48, 48), ramp: Ramp.glyph(color, theme: theme))
        } else {
            HUD.icon(canvas, context, "printer", center: Point(center.x, center.y - 2), size: 24, tone: look.tone)
        }
        // The ring is open at the bottom: the layer count sits in the gap,
        // above the bezel's little plate.
        if let layers {
            let y = center.y + Int(PrinterScreen.ringRadius) - 14
            if showsProgress, p.phase != .finished {
                canvas.text("LAYER", at: Point(center.x, y - 11), font: fonts.tiny, theme.textDim, align: .center)
            }
            let font = fonts.small.width(of: layers) <= 46 ? fonts.small : fonts.tiny
            canvas.text(layers, at: Point(center.x, y + (font === fonts.small ? 0 : 2)), font: font, theme.text, align: .center)
        }
    }

    private func drawSummary(_ canvas: Canvas, _ context: RenderContext, _ p: PrinterStatus, _ look: Look) {
        let theme = context.theme
        let fonts = context.fonts
        let x = 122, right = canvas.width - 8
        let width = right - x
        let color = look.tone.color(theme)

        // What can be said when the printer cannot be heard.
        if look.dim {
            let words = PrinterScreen.linkWords(p, timeZone: timeZone)
            canvas.text(words.head.uppercased(), at: Point(x, 34), font: fonts.heading, look.tone == .dim ? theme.text : color, maxWidth: width)
            let lines = words.text + (words.command.map { " Run \($0)." } ?? "")
            canvas.paragraph(lines, in: Rect(x, 60, width, 62), font: fonts.small, theme.textDim, lineSpacing: 1)
            return
        }

        if let file = p.file, !file.isEmpty, p.phase != .idle, p.phase != .unknown {
            canvas.text(file, at: Point(x, 27), font: fonts.labelBold, theme.text, maxWidth: width)
        } else {
            canvas.text(p.phase == .idle ? "NO JOB" : look.word.uppercased(), at: Point(x, 28), font: fonts.tiny, theme.textDim)
        }

        switch p.phase {
        case .printing, .paused:
            if let seconds = p.secondsLeft {
                let text = PrinterScreen.timeLeft(seconds)
                let font = text.count > 4 ? fonts.displayLarge : fonts.numeral
                let ink = XKit.digitInk(font)
                let y = 46 + (font === fonts.numeral ? 0 : 8) - ink.top
                let w = XKit.digits(canvas, text, at: Point(x, y), font: font, color, align: .left)
                canvas.text("LEFT", at: Point(x + w + 5, y + ink.top + ink.height - 8), font: fonts.tiny, theme.textDim)
            } else {
                canvas.text(look.word.uppercased(), at: Point(x, 50), font: fonts.titleLarge, color)
            }
            if p.phase == .paused {
                canvas.text((p.stage ?? "Paused").uppercased(), at: Point(x, 104), font: fonts.small, color, maxWidth: width)
            } else {
                // When it ends and, if it is not plain printing, what it is
                // doing; a shorter form when both do not fit, and what it is
                // doing alone when even that is too long (the time left is
                // in large digits above it).
                let done = p.finishDate.map { PrinterScreen.clock($0, now: context.date, timeZone: timeZone) }
                let stage = p.stage.flatMap { $0 == "Printing" ? nil : $0.uppercased() }
                var line = [done.map { "DONE " + $0 }, stage].compactMap { $0 }.joined(separator: " · ")
                if fonts.small.width(of: line) > width, let done, let stage { line = done + " · " + stage }
                if fonts.small.width(of: line) > width, let stage { line = stage }
                canvas.text(line, at: Point(x, 104), font: fonts.small, theme.textDim, maxWidth: width)
            }
        case .preparing:
            canvas.paragraph((p.stage ?? "Getting ready").uppercased(), in: Rect(x, 50, width, 44), font: fonts.heading, color, lineSpacing: 0, maxLines: 2)
            var line = [String]()
            if let seconds = p.secondsLeft, seconds > 0 { line.append(PrinterScreen.timeLeft(seconds) + " TO GO") }
            if let done = p.finishDate, (p.secondsLeft ?? 0) > 0 { line.append("DONE " + PrinterScreen.clock(done, now: context.date, timeZone: timeZone)) }
            canvas.text(line.joined(separator: " · "), at: Point(x, 104), font: fonts.small, theme.textDim, maxWidth: width)
        case .finished, .failed, .cancelled:
            canvas.text(look.word.uppercased(), at: Point(x, 50), font: fonts.display, color)
            var line = ""
            if let ended = p.endedAt {
                line = (p.phase == .finished ? "AT " : "ENDED ") + PrinterScreen.clock(ended, now: context.date, timeZone: timeZone)
            } else if p.phase == .failed, p.error == nil {
                line = "NO ERROR CODE GIVEN"
            }
            canvas.text(line, at: Point(x, 86), font: fonts.body, theme.text, maxWidth: width)
            canvas.text(p.phase == .finished ? "TAKE IT OFF THE PLATE" : "", at: Point(x, 106), font: fonts.tiny, theme.textDim)
        case .idle, .unknown:
            canvas.text(look.word.uppercased(), at: Point(x, 44), font: fonts.display, color)
            if let file = p.file, !file.isEmpty {
                canvas.text("LAST JOB", at: Point(x, 80), font: fonts.tiny, theme.textDim)
                canvas.text(file, at: Point(x, 90), font: fonts.label, theme.text, maxWidth: width)
                if let ended = p.endedAt {
                    canvas.text("ENDED " + PrinterScreen.clock(ended, now: context.date, timeZone: timeZone), at: Point(x, 108), font: fonts.tiny, theme.textDim)
                }
            }
        }
    }

    // MARK: Middle band: heat

    private func drawHeat(_ canvas: Canvas, _ context: RenderContext, _ p: PrinterStatus, _ look: Look) {
        var items: [(icon: String, label: String, heat: PrinterStatus.Heat?, full: Double)] = []
        let nozzleLabel = p.nozzles.count > 1 ? (p.activeNozzle == 0 ? "Nozzle R" : "Nozzle L") : "Nozzle"
        items.append(("nozzle", nozzleLabel, p.hotend, 300))
        items.append(("bed", "Bed", p.bed, 110))
        items.append(("chamber", "Chamber", p.chamber, 60))
        var area = Rect(6, 124, canvas.width - 12, 44)
        let gap = 3
        let width = (area.w - gap * 2) / 3
        for (i, item) in items.enumerated() {
            let rect = i == 2 ? area : area.sliceLeft(width)
            if i < 2 { _ = area.sliceLeft(gap) }
            drawHeater(canvas, context, rect, icon: item.icon, label: item.label, heat: look.dim ? nil : item.heat, full: item.full)
        }
    }

    private func drawHeater(_ canvas: Canvas, _ context: RenderContext, _ rect: Rect, icon: String, label: String, heat: PrinterStatus.Heat?, full: Double) {
        let theme = context.theme
        let fonts = context.fonts
        let tone: HUD.Tone = heat == nil ? .dim : (heat!.isHeating ? .warn : (heat!.target != nil ? .accent : .dim))
        let inner = HUD.panel(canvas, context, rect, tone: tone)
        HUD.icon(canvas, context, icon, at: Point(inner.x - 2, inner.y + 3), size: 16, tone: tone)
        let x = inner.x + 17
        canvas.text(label.uppercased(), at: Point(x, inner.y), font: fonts.tiny, theme.textDim)
        guard let heat else {
            canvas.text("--", at: Point(x, inner.y + 9), font: fonts.labelBold, theme.textDim)
            return
        }
        let now = "\(Int(heat.current.rounded()))"
        let w = canvas.text(now, at: Point(x, inner.y + 9), font: fonts.labelBold, heat.target != nil ? tone.color(theme) : theme.text)
        if let target = heat.target {
            canvas.text("/\(Int(target.rounded()))", at: Point(x + w + 1, inner.y + 12), font: fonts.small, theme.textDim)
        } else {
            canvas.text("C", at: Point(x + w + 2, inner.y + 15), font: fonts.tiny, theme.textDim)
        }
        // A thin bar: towards the target while there is one, else against
        // what the heater can reach, so a cooling bed still reads as warm.
        let value: Double
        if let target = heat.target { value = max(0, min(1, (heat.current - 20) / max(1, target - 20))) }
        else { value = max(0, min(1, (heat.current - 20) / (full - 20))) }
        HUD.bar(canvas, context, Rect(inner.x, inner.maxY - 3, inner.w, 3), value: value, tone: tone, segments: 14)
    }

    // MARK: Bottom band: filament

    private func drawFilament(_ canvas: Canvas, _ context: RenderContext, _ p: PrinterStatus, _ look: Look) {
        let theme = context.theme
        let fonts = context.fonts
        let rect = Rect(6, 170, canvas.width - 12, 64)
        let inner = HUD.panel(canvas, context, rect, tone: .dim)
        guard !p.slots.isEmpty else {
            canvas.text("NO FILAMENT REPORTED", at: Point(inner.midX, inner.midY - 4), font: fonts.tiny, theme.textDim, align: .center)
            return
        }
        // Units side by side, a little apart; many slots get smaller spools.
        var groups: [[PrinterStatus.Slot]] = []
        for slot in p.slots {
            if let last = groups.last, last[0].unit == slot.unit { groups[groups.count - 1].append(slot) } else { groups.append([slot]) }
        }
        let count = p.slots.count
        let groupGap = groups.count > 2 ? 8 : 12
        let room = inner.w - groupGap * (groups.count - 1)
        let large = room / count >= 30
        let pitch = min(large ? 38 : 20, room / count)
        let size = large ? 24 : 16
        let total = pitch * count + groupGap * (groups.count - 1)
        var x = inner.x + (inner.w - total) / 2
        for group in groups {
            let groupWidth = pitch * group.count
            let unit = group[0].unit
            let caption = unit == PrinterStatus.Slot.external ? "SPOOL HOLDER" : (groups.count > 1 ? "AMS \(PrinterScreen.unitLetter(unit))" : "FILAMENT")
            canvas.text(caption, at: Point(x + groupWidth / 2, inner.y), font: fonts.tiny, theme.textDim, align: .center)
            for slot in group {
                let box = Rect(x + (pitch - size) / 2, inner.y + (large ? 13 : 18), size, size)
                drawSpool(canvas, context, box, slot, dim: look.dim)
                if large {
                    let label = slot.isEmpty ? "--" : String(slot.material.prefix(6)).uppercased()
                    canvas.text(label, at: Point(box.midX, box.maxY + 4), font: fonts.tiny, slot.active && !look.dim ? theme.text : theme.textDim, align: .center, maxWidth: pitch)
                } else if slot.active, !look.dim {
                    canvas.text(String(slot.material.prefix(6)).uppercased(), at: Point(box.midX, box.maxY + 5), font: fonts.tiny, theme.text, align: .center)
                }
                x += pitch
            }
            x += groupGap
        }
    }

    /// One spool, painted in the filament's own colour: the only colours on
    /// the page that are not the theme's. The rim keeps a neutral tone, so
    /// black and white filament both stand out from the background.
    private func drawSpool(_ canvas: Canvas, _ context: RenderContext, _ box: Rect, _ slot: PrinterStatus.Slot, dim: Bool) {
        let theme = context.theme
        let name = "icon-spool-\(box.w <= 16 ? 16 : 24)"
        if let color = slot.color {
            let rim = theme.textDim.mixed(with: theme.text, 0.35)
            let face = dim ? color.mixed(with: theme.background, 0.6) : color
            if let art = HUD.art(context, name) {
                canvas.draw(art, in: box, ramp: Ramp([theme.background, rim.mixed(with: theme.background, 0.5), rim, face.mixed(with: rim, 0.35), face, face]))
            } else {
                canvas.fillCircle(center: Point(box.midX, box.midY), radius: Double(box.w) / 2 - 1, rim)
                canvas.fillCircle(center: Point(box.midX, box.midY), radius: Double(box.w) / 2 - 2.5, face)
                canvas.fillCircle(center: Point(box.midX, box.midY), radius: Double(box.w) / 5, theme.panel)
            }
        } else if let art = HUD.art(context, name) {
            canvas.draw(art, in: box, ramp: Ramp.glyph(theme.edge, theme: theme), opacity: 0.8)
        } else {
            canvas.ring(center: Point(box.midX, box.midY), radius: Double(box.w) / 2 - 2, thickness: 1.5, startDegrees: 0, endDegrees: 360, theme.edge)
        }
        if slot.color != nil {
            // Painted rims vanish at this size; a drawn one keeps black
            // filament visible on the dark plate.
            let c = Point(box.midX, box.midY)
            canvas.ring(center: c, radius: Double(box.w) / 2 - 0.5, thickness: 1.2, startDegrees: 0, endDegrees: 360, theme.textDim.mixed(with: theme.text, dim ? 0 : 0.3))
        }
        if slot.active, !dim {
            XKit.brackets(canvas, box.inset(-4), theme.accent, length: 5)
        }
    }

    // MARK: Trouble

    /// The lower half as an alert plate: what part, how grave, and the code
    /// to look up.
    private func drawAlert(_ canvas: Canvas, _ context: RenderContext, _ p: PrinterStatus, _ error: PrinterStatus.Problem, _ look: Look) {
        let theme = context.theme
        let fonts = context.fonts
        let tone: HUD.Tone = p.phase == .failed || error.severity == "fatal" ? .danger : .warn
        let rect = Rect(6, 126, canvas.width - 12, 106)
        let inner = HUD.panel(canvas, context, rect, tone: tone, highlighted: true)
        HUD.icon(canvas, context, "needs-you", at: Point(inner.x + 2, inner.y + 4), size: 24, tone: tone)
        var head = [String]()
        if let part = error.part { head.append(part) }
        if let severity = error.severity { head.append(severity) }
        if head.isEmpty { head.append("Printer error") }
        canvas.text(head.joined(separator: " · ").uppercased(), at: Point(inner.x + 34, inner.y + 2), font: fonts.heading, tone.color(theme), maxWidth: inner.w - 36)
        var what = p.stage ?? (p.phase == .failed ? "Job stopped" : look.word)
        if p.phase == .failed, let layer = p.layer, let total = p.totalLayers { what = "Stopped at layer \(layer) of \(total)" }
        canvas.text(what.uppercased(), at: Point(inner.x + 34, inner.y + 25), font: fonts.small, theme.textDim, maxWidth: inner.w - 36)
        // The code is what the printer's help pages are looked up by.
        let codeFont = fonts.body.width(of: error.code) <= inner.w - 8 ? fonts.body : fonts.small
        canvas.text(error.code, at: Point(inner.midX, inner.y + 47), font: codeFont, theme.text, align: .center, maxWidth: inner.w - 4)
        canvas.text("LOOK THE CODE UP ON THE PRINTER'S SCREEN", at: Point(inner.midX, inner.y + 68), font: fonts.tiny, theme.textDim, align: .center, maxWidth: inner.w - 4)
        var temps = [String]()
        if let h = p.hotend { temps.append("NOZZLE \(Int(h.current.rounded()))") }
        if let b = p.bed { temps.append("BED \(Int(b.current.rounded()))") }
        if let c = p.chamber { temps.append("CHAMBER \(Int(c.current.rounded()))") }
        canvas.text(temps.joined(separator: "   "), at: Point(inner.midX, inner.maxY - 10), font: fonts.tiny, theme.textDim, align: .center, maxWidth: inner.w - 4)
    }

    // MARK: No printer

    private func drawSetup(_ canvas: Canvas, _ context: RenderContext) {
        let theme = context.theme
        let fonts = context.fonts
        let rect = Rect(24, 44, canvas.width - 48, 160)
        let inner = HUD.panel(canvas, context, rect, tone: .accent)
        if let art = HUD.art(context, "icon-printer-48") {
            canvas.draw(art, in: Rect(inner.midX - 24, inner.y + 6, 48, 48), ramp: Ramp.glyph(theme.accent, theme: theme))
        } else {
            HUD.icon(canvas, context, "printer", center: Point(inner.midX, inner.y + 30), tone: .accent)
        }
        canvas.text("NO PRINTER SET UP", at: Point(inner.midX, inner.y + 62), font: fonts.heading, theme.text, align: .center, maxWidth: inner.w)
        canvas.text("On this computer, run", at: Point(inner.midX, inner.y + 88), font: fonts.small, theme.textDim, align: .center, maxWidth: inner.w)
        canvas.text("glancectl printer add", at: Point(inner.midX, inner.y + 104), font: fonts.body, theme.accent, align: .center, maxWidth: inner.w)
        canvas.text("BAMBU LAB PRINTERS ON YOUR NETWORK", at: Point(inner.midX, inner.y + 130), font: fonts.tiny, theme.textDim, align: .center, maxWidth: inner.w)
    }

    /// A printer Glance has not heard from since it started: one plate
    /// that says why and what to run, in place of gauges with nothing in them.
    private func drawUnheard(_ canvas: Canvas, _ context: RenderContext, _ p: PrinterStatus, _ look: Look) {
        let theme = context.theme
        let fonts = context.fonts
        let words = PrinterScreen.linkWords(p, timeZone: timeZone)
        let rect = Rect(24, 44, canvas.width - 48, 160)
        let inner = HUD.panel(canvas, context, rect, tone: look.tone)
        let ink = look.tone == .dim ? theme.textDim : look.tone.color(theme)
        if let art = HUD.art(context, "icon-printer-48") {
            canvas.draw(art, in: Rect(inner.midX - 24, inner.y + 2, 48, 48), ramp: Ramp.glyph(ink, theme: theme))
        }
        canvas.text(words.head.uppercased(), at: Point(inner.midX, inner.y + 56), font: fonts.heading, look.tone == .dim ? theme.text : ink, align: .center, maxWidth: inner.w)
        let lines = canvas.paragraph(words.text, in: Rect(inner.x + 6, inner.y + 82, inner.w - 12, 42), font: fonts.small, theme.textDim, align: .center, lineSpacing: 1, maxLines: 3)
        if let command = words.command {
            canvas.text(command, at: Point(inner.midX, inner.y + 89 + lines * 14), font: fonts.body, theme.accent, align: .center, maxWidth: inner.w)
        }
    }

    // MARK: Words

    /// What to say about a printer that cannot be heard: a headline, a
    /// sentence, and the command that helps, when one does.
    struct LinkWords: Equatable {
        var head: String
        var text: String
        var command: String?
    }

    static func linkWords(_ p: PrinterStatus, timeZone: TimeZone) -> LinkWords {
        var seen = ""
        if let at = p.updatedAt {
            seen = " Last heard \(clock(at, now: Date.distantFuture, timeZone: timeZone))."
        }
        switch p.link {
        case .connecting:
            return LinkWords(head: "Connecting", text: "Looking for the printer on the network.")
        case .silent:
            return LinkWords(head: "No data", text: "Connected, but the printer sends nothing. If this stays, turn on LAN Only and Developer Mode on the printer.")
        case .offline(.unreachable):
            return LinkWords(head: "Offline", text: "No answer at its address: off, asleep or on another network." + seen, command: p.updatedAt == nil ? "glancectl printer test" : nil)
        case .offline(.accessDenied):
            return LinkWords(head: "Access code", text: "The printer refused the access code. Set it up again with the code on its screen.", command: "glancectl printer add")
        case .offline(.certificateChanged):
            return LinkWords(head: "Not trusted", text: "Not the certificate Glance remembers. If the printer was reset, set it up again.", command: "glancectl printer add")
        case .offline(.other(let why)):
            return LinkWords(head: "Offline", text: why + "." + seen, command: p.updatedAt == nil ? "glancectl printer test" : nil)
        case .online:
            return LinkWords(head: "", text: "")
        }
    }

    /// `1:48` for an hour and 48 minutes; `0:07` under an hour.
    static func timeLeft(_ seconds: Int) -> String {
        let minutes = max(0, (seconds + 59) / 60)
        return String(format: "%d:%02d", minutes / 60, minutes % 60)
    }

    /// `16:42`, with the weekday in front when it is not today.
    static func clock(_ date: Date, now: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.hour, .minute, .weekday], from: date)
        let time = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        if now == Date.distantFuture || calendar.isDate(date, inSameDayAs: now) { return time }
        let days = ["SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"]
        return days[((parts.weekday ?? 1) - 1) % 7] + " " + time
    }

    /// Material units are lettered: A, B, C, D; the single-spool ones by number.
    static func unitLetter(_ unit: Int) -> String {
        unit < 26 ? String(UnicodeScalar(UInt8(65 + unit))) : "\(unit - 127)"
    }
}
