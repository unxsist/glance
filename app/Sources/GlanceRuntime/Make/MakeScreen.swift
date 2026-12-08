import Foundation
import GlanceControl
import GlanceCore

/// The board's "being made" page for one job: the request, the five steps
/// with the one being worked on lit, the agent's latest draft as a
/// thumbnail, what it is doing now, and real progress. When the page is
/// ready it offers Install (with a confirm sheet showing what the code
/// does) and Discard; when it failed it says why in plain words.
public final class MakeScreen: Screen {
    public static func pageID(_ jobID: String) -> String { "make:" + jobID }

    public let maker: PageMaker
    public let jobID: String
    public let boardID: String
    public var id: String { Self.pageID(jobID) }
    public var title: String { "MAKING" }

    private var pressed: Point?
    private var hits: [String: Rect] = [:]
    private var confirming = false
    private var thumbnail: (key: String, bitmap: Bitmap)?
    private var note: String?

    public init(maker: PageMaker, jobID: String, boardID: String) {
        self.maker = maker
        self.jobID = jobID
        self.boardID = boardID
    }

    /// Once a second while working, for the clock and the pulsing step.
    public var framesPerSecond: Int {
        maker.job(jobID)?.read { $0.status == .working } == true ? 1 : 0
    }

    public func setPressed(_ point: Point?) { pressed = point }

    public func draw(_ canvas: Canvas, _ context: RenderContext) {
        HUD.background(canvas, context)
        hits = [:]
        guard let job = maker.job(jobID) else {
            HUD.header(canvas, context, title: "Make a page")
            canvas.text("THIS JOB IS GONE", at: Point(160, 110), font: context.fonts.label, context.theme.textDim, align: .center)
            return
        }
        let snapshot = job.read { j in
            (status: j.status, stage: j.stageLabel, progress: j.progress, steps: j.steps, attempt: j.attempt, max: j.maxAttempts,
             activity: j.activity.last?.text, cost: j.costUSD, message: j.message, started: j.started, finished: j.finished,
             title: j.manifest?["title"]?.string, summary: j.manifest?["summary"]?.string, trust: j.trust, name: j.plannedName)
        }
        switch snapshot.status {
        case .working:
            drawWorking(canvas, context, job, snapshot.stage, snapshot.progress, snapshot.steps, snapshot.attempt, snapshot.max,
                        snapshot.activity, snapshot.cost, snapshot.started)
        case .ready:
            confirming ? drawConfirm(canvas, context, job, snapshot.trust, snapshot.title ?? snapshot.name ?? "page")
                       : drawReady(canvas, context, job, snapshot.title, snapshot.summary, snapshot.trust, snapshot.cost)
        default:
            drawEnded(canvas, context, job, snapshot.status, snapshot.message)
        }
    }

    // MARK: Working

    private func drawWorking(_ canvas: Canvas, _ context: RenderContext, _ job: MakeJob, _ stage: String, _ progress: Double,
                             _ steps: [MakeStep], _ attempt: Int, _ maxAttempts: Int, _ activity: String?, _ cost: Double?, _ started: Date) {
        let theme = context.theme
        let fonts = context.fonts
        let elapsed = Int(Date().timeIntervalSince(started))
        HUD.header(canvas, context, title: job.request.refine == nil ? "Making a page" : "Changing \(job.request.refine!)",
                   trailing: String(format: "%d:%02d", elapsed / 60, elapsed % 60))
        // The request, in the user's words.
        canvas.paragraph(Self.printable("\"\(job.request.prompt)\"", fonts.small), in: Rect(10, 27, 300, 32), font: fonts.small, theme.text, lineSpacing: 2, maxLines: 2)
        // Steps on the left.
        var y = 66
        for step in steps {
            let tone: HUD.Tone
            let icon: String
            switch step.state {
            case .done: (tone, icon) = (.ok, "done")
            case .active: (tone, icon) = (.accent, "running")
            case .failed: (tone, icon) = (.danger, "failed")
            case .pending: (tone, icon) = (.dim, "more")
            }
            if step.state == .active {
                canvas.fill(Rect(6, y - 2, 152, 21), theme.accent.faded(0.12 + 0.1 * context.pulse()))
            }
            HUD.icon(canvas, context, icon, at: Point(10, y + 1), size: 16, tone: tone)
            canvas.text(step.label.uppercased(), at: Point(32, y + 1), font: fonts.labelSmall,
                        step.state == .pending ? theme.textDim : theme.text, maxWidth: 124)
            y += 22
        }
        // The latest draft on the right.
        drawThumbnail(canvas, context, job, Rect(166, 64, 146, 112), empty: "NO DRAFT YET")
        // What the agent is doing now, and the bar.
        // What it is doing now; the stage itself is on the line below.
        let now = activity.flatMap { $0.caseInsensitiveCompare(stage) == .orderedSame ? nil : $0 }
            ?? job.agent.displayName + (job.model.map { " (\($0))" } ?? "")
        canvas.text(Self.printable(now.uppercased(), fonts.tiny), at: Point(10, 180), font: fonts.tiny, theme.textDim, maxWidth: 300)
        HUD.bar(canvas, context, Rect(10, 192, 300, 8), value: progress, segments: 30)
        var meta = [stage.uppercased()]
        if attempt > 1 { meta.append("TRY \(attempt)/\(maxAttempts)") }
        if let cost { meta.append(String(format: "$%.2f", cost)) }
        canvas.text(Self.printable(meta.joined(separator: "  ·  "), fonts.small), at: Point(10, 206), font: fonts.small, theme.accent, maxWidth: 200)
        canvas.text("HOLD TO CANCEL", at: Point(310, 208), font: fonts.tiny, theme.textDim, align: .right)
    }

    /// The agent's latest draft (or the checked render), scaled into `rect`.
    private func drawThumbnail(_ canvas: Canvas, _ context: RenderContext, _ job: MakeJob, _ rect: Rect, empty: String) {
        let theme = context.theme
        let inner = HUD.panel(canvas, context, rect, title: "Draft")
        let fit = fitted(320, 240, in: inner)
        if let bitmap = thumb(job, theme: theme.name.lowercased(), size: (fit.w, fit.h)) {
            canvas.draw(bitmap, at: Point(fit.x, fit.y))
        } else {
            canvas.fill(fit, theme.background)
            HUD.icon(canvas, context, "sparkle", center: Point(fit.midX, fit.midY - 8), size: 24, tone: .dim)
            canvas.text(empty, at: Point(fit.midX, fit.midY + 10), font: fonts(context).tiny, theme.textDim, align: .center)
        }
    }

    private func fonts(_ context: RenderContext) -> Fonts { context.fonts }

    private func fitted(_ w: Int, _ h: Int, in rect: Rect) -> Rect {
        let scale = min(Double(rect.w) / Double(w), Double(rect.h) / Double(h))
        let fw = Int(Double(w) * scale), fh = Int(Double(h) * scale)
        return Rect(rect.x + (rect.w - fw) / 2, rect.y + (rect.h - fh) / 2, fw, fh)
    }

    private func thumb(_ job: MakeJob, theme: String, size: (Int, Int)) -> Bitmap? {
        let candidates = ["final/\(theme).png", "previews/\(theme).png", "previews/neon.png"].map { job.directory.appendingPathComponent($0) }
        for url in candidates {
            guard let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { continue }
            let key = "\(url.path)|\(date.timeIntervalSince1970)|\(size.0)x\(size.1)"
            if let thumbnail, thumbnail.key == key { return thumbnail.bitmap }
            guard let data = try? Data(contentsOf: url), let bitmap = try? Bitmap(png: data) else { continue }
            let small = bitmap.scaled(width: size.0, height: size.1)
            thumbnail = (key, small)
            return small
        }
        return nil
    }

    // MARK: Ready

    private func drawReady(_ canvas: Canvas, _ context: RenderContext, _ job: MakeJob, _ title: String?, _ summary: String?,
                           _ trust: MakeTrustSummary?, _ cost: Double?) {
        let theme = context.theme
        let fonts = context.fonts
        HUD.header(canvas, context, title: "Page ready", trailing: cost.map { String(format: "$%.2f", $0) })
        drawThumbnail(canvas, context, job, Rect(6, 28, 170, 134), empty: "NO PICTURE")
        var y = 30
        canvas.text(Self.printable((title ?? "New page").uppercased(), fonts.labelBold), at: Point(184, y), font: fonts.labelBold, theme.text, maxWidth: 130)
        y += 20
        if let summary {
            y += canvas.paragraph(Self.printable(summary, fonts.small), in: Rect(184, y, 130, 48), font: fonts.small, theme.textDim, maxLines: 4) * 12 + 6
        }
        for line in (trust?.summaryLines ?? []).prefix(max(0, (160 - y) / 11)) {
            let care = line.hasPrefix("CAREFUL")
            canvas.text(line, at: Point(184, y), font: fonts.tiny, care ? theme.warn : theme.accent, maxWidth: 130)
            y += 11
        }
        if let note {
            canvas.text(note.uppercased(), at: Point(160, 168), font: fonts.tiny, theme.warn, align: .center, maxWidth: 300)
        }
        let install = Rect(8, 182, 148, 44)
        let discard = Rect(164, 182, 148, 44)
        HUD.button(canvas, context, install, label: "Install", tone: .ok, pressed: pressed.map(install.contains) ?? false)
        HUD.button(canvas, context, discard, label: "Discard", tone: .dim, pressed: pressed.map(discard.contains) ?? false)
        hits = ["install": install, "discard": discard]
    }

    /// The confirm sheet. Install sits on the other side from the button
    /// that opened it, so a double tap cannot confirm.
    private func drawConfirm(_ canvas: Canvas, _ context: RenderContext, _ job: MakeJob, _ trust: MakeTrustSummary?, _ title: String) {
        let theme = context.theme
        let fonts = context.fonts
        HUD.header(canvas, context, title: "Page ready")
        let care = trust?.needsCare == true
        var body = HUD.sheet(canvas, context, Rect(6, 24, 308, 212), title: "Install \(title)?", tone: care ? .warn : .accent)
        let bar = body.sliceBottom(46)
        canvas.text("RUNS AS YOU, ON THIS COMPUTER", at: Point(body.x, body.y), font: fonts.tiny, theme.textDim, maxWidth: body.w)
        var y = body.y + 14
        for line in (trust?.summaryLines ?? []).prefix(max(1, (body.maxY - y) / 13)) {
            canvas.text(line, at: Point(body.x + 4, y), font: fonts.small, line.hasPrefix("CAREFUL") ? theme.warn : theme.text, maxWidth: body.w - 8)
            y += 13
        }
        let left = Rect(bar.x, bar.y + 2, bar.w / 2 - 4, 44)
        let right = Rect(bar.midX + 4, bar.y + 2, bar.w / 2 - 4, 44)
        HUD.button(canvas, context, left, label: "Cancel", tone: .dim, pressed: pressed.map(left.contains) ?? false)
        if care {
            // Code that needs care is approved where its source can be read.
            canvas.paragraph("NEEDS CARE: READ IT AND INSTALL IT IN THE STUDIO", in: right.inset(dx: 4, dy: 6), font: fonts.tiny, theme.warn, maxLines: 3)
            hits = ["cancel": left]
        } else {
            HUD.button(canvas, context, right, label: "Install", tone: .ok, pressed: pressed.map(right.contains) ?? false)
            hits = ["cancel": left, "confirm": right]
        }
    }

    // MARK: Ended

    private func drawEnded(_ canvas: Canvas, _ context: RenderContext, _ job: MakeJob, _ status: MakeStatus, _ message: String?) {
        let theme = context.theme
        let fonts = context.fonts
        let declined = status == .declined
        HUD.header(canvas, context, title: declined ? "Can't make this one" : (status == .installed ? "Installed" : "Could not make it"))
        canvas.paragraph(Self.printable("\"\(job.request.prompt)\"", fonts.small), in: Rect(10, 28, 300, 30), font: fonts.small, theme.textDim, lineSpacing: 2, maxLines: 2)
        let box = HUD.panel(canvas, context, Rect(8, 62, 304, 110), title: declined ? "Why" : "What happened",
                            tone: declined ? .warn : .danger, highlighted: false)
        HUD.icon(canvas, context, declined ? "needs-you" : "failed", at: Point(box.x + 2, box.y + 2), size: 24, tone: declined ? .warn : .danger)
        canvas.paragraph(Self.printable(message ?? status.rawValue, fonts.small), in: Rect(box.x + 32, box.y + 2, box.w - 34, box.h - 4), font: fonts.small, theme.text, lineSpacing: 2)
        let dismiss = Rect(8, 182, 148, 44)
        let again = Rect(164, 182, 148, 44)
        HUD.button(canvas, context, dismiss, label: "Dismiss", tone: .dim, pressed: pressed.map(dismiss.contains) ?? false)
        hits = ["dismiss": dismiss]
        if status == .failed {
            HUD.button(canvas, context, again, label: "Try again", tone: .accent, pressed: pressed.map(again.contains) ?? false)
            hits["again"] = again
        }
    }

    /// Text from the agent, with typographic characters the bitmap fonts
    /// lack replaced by plain ones (else they draw as "?").
    static func printable(_ text: String, _ font: Font) -> String {
        let plain: [Unicode.Scalar: String] = ["\u{201C}": "\"", "\u{201D}": "\"", "\u{201E}": "\"", "\u{2018}": "'", "\u{2019}": "'",
                                              "\u{2014}": "-", "\u{2013}": "-", "\u{2026}": "...", "\u{00B7}": "-", "\u{2192}": "->", "\u{00A0}": " "]
        var out = ""
        for scalar in text.unicodeScalars {
            if font.has(scalar) || scalar == " " { out.unicodeScalars.append(scalar) } else { out += plain[scalar] ?? "" }
        }
        return out
    }

    // MARK: Touch

    public func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        guard let job = maker.job(jobID) else { return false }
        let status = job.read { $0.status }
        switch gesture {
        case .longPress:
            if status == .working {
                try? maker.cancel(jobID)
                return true
            }
            return false
        case .tap(let p):
            guard let hit = hits.first(where: { $0.value.contains(p) })?.key else { return false }
            note = nil
            switch hit {
            case "install":
                confirming = true
            case "cancel":
                confirming = false
            case "confirm":
                confirming = false
                do { try maker.approve(jobID, by: "board \(boardID)") } catch { note = "\(error)" }
            case "discard", "dismiss":
                try? maker.discard(jobID)
            case "again":
                var request = job.request
                request.boards = [boardID]
                request.origin = "board \(boardID)"
                do {
                    try maker.discard(jobID)
                    try maker.start(request)
                } catch { note = "\(error)" }
            default:
                return false
            }
            return true
        default:
            return false
        }
    }
}
