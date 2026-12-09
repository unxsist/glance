import Foundation
import GlanceCockpit
import GlanceControl
import GlanceCore
import GlanceProtocol
import GlanceScreens

/// A wall as a UI shows it. A value: take a fresh one after `.boards` changes.
public struct WallSnapshot: Equatable, Sendable {
    public struct Board: Equatable, Sendable {
        public var id: String
        public var name: String
        public var column: Int
        public var row: Int
        public var flipped: Bool
        public var pinned: Bool
        public var status: BoardStatus
        /// What the board does right now: `wall` (part of a spanning page),
        /// `own` (its own pages), `pinned`, `companion` (a session's detail
        /// next to the list), `prompt` (a request), `missing`, `arranging`.
        public var role: String
        public var page: String?
        /// Its picture on the wall canvas, in panel pixels.
        public var rect: Rect
        /// Its outline (bezel) on the wall canvas, in panel pixels.
        public var outlineX: Double
        public var outlineY: Double
    }

    public var settings: WallSettings
    /// The wall canvas in panel pixels, bezels included.
    public var width: Int
    public var height: Int
    public var columns: Int
    public var rows: Int
    public var boards: [Board]
    /// `split` (every board its own pages), `span` (a wall page),
    /// `arranging`, `identifying`.
    public var mode: String
    public var page: String
    public var pages: [String]
    /// Gap between neighbouring pictures, in panel pixels and millimetres.
    public var gapX: Int?
    public var gapY: Int?
    public var sync: WallSync.Stats
    /// While arranging: the boards tapped so far, in order, and those taking part.
    public var arrangeOrder: [String]?
    public var arrangeBoards: [String]?
}

extension GlanceEngine {
    // MARK: - Public API (any thread)

    /// The wall, or nil when the boards are not arranged into one.
    public var wall: WallSnapshot? { sync { wallSnapshotLocked() } }

    /// Every page a wall can show: `split`, then the wall pages.
    public var wallPages: [PageInfo] {
        [PageInfo(id: WallSettings.split, name: "Each board its own", summary: "Every board shows its own pages", source: .catalog)]
            + WallCatalog.all.map { PageInfo(id: $0.id, name: $0.name, summary: $0.summary, source: .catalog) }
    }

    /// Arranges boards into a wall (nil: no wall). Saved in the config.
    public func setWall(_ settings: WallSettings?) {
        queue.async { [self] in setWallLocked(settings) }
    }

    /// Changes the wall's settings (spacing, pages, pins...). No-op without a wall.
    public func updateWall(_ change: @escaping (inout WallSettings) -> Void) {
        queue.async { [self] in
            guard var s = wallState.settings else { return }
            change(&s)
            setWallLocked(s)
        }
    }

    /// Shows a wall page on every board of the wall (`split`: each its own
    /// pages again; `next`, `prev`). False for an unknown page or no wall.
    @discardableResult
    public func showWallPage(_ id: String) -> Bool {
        sync { showWallPageLocked(id, at: time) }
    }

    /// Starts arranging by touch: every board (or those given) shows TAP;
    /// tapping them left to right (top row first) sets the order. With
    /// `columns`, the order wraps into rows of that many.
    public func arrangeWall(boards: [String]? = nil, columns: Int? = nil) {
        queue.async { [self] in
            let live = controllers.values.sorted { $0.order < $1.order }.filter { $0.status == .live }.map(\.id)
            let candidates = (boards?.filter { controllers[$0] != nil } ?? live)
            guard !candidates.isEmpty else { return }
            wallState.arranging = WallState.ArrangeSession(candidates: candidates, columns: columns.map { max(1, $0) },
                                                           startedAt: time, lastActivity: time, base: wallState.settings)
            wallState.arrangeScreens = [:]
            log("wall: arranging \(candidates.count) boards; tap them left to right")
            emit(.boards)
        }
    }

    /// Stops arranging and keeps the wall as it was.
    public func cancelArranging() {
        queue.async { [self] in
            guard wallState.arranging != nil else { return }
            endArranging()
        }
    }

    /// Every board shows its name and place for a few seconds, big.
    public func identifyBoards(seconds: Double = 6) {
        queue.async { [self] in
            wallState.identifyUntil = time + seconds
            wallState.arrangeScreens = [:]
            emit(.boards)
        }
    }

    /// What the wall shows now, as one picture: each board's current frame
    /// in its place; with `bezels`, in the board's bezel as on the desk.
    /// With `fromBoards`, virtual boards give their own pixels (what their
    /// links really delivered).
    public func wallPicture(scale: Int = 1, bezels: Bool = false, fromBoards: Bool = false) -> Bitmap? {
        let (geometry, parts): (WallGeometry?, [String: Bitmap]) = sync {
            guard let g = wallState.geometry else { return (nil, [:]) }
            var parts: [String: Bitmap] = [:]
            for id in g.boards {
                guard let c = controllers[id], c.status == .live else { continue }
                parts[id] = fromBoards ? (c.virtualBoard?.snapshot() ?? c.latestFrame) : c.latestFrame
            }
            return (g, parts)
        }
        guard let geometry else { return nil }
        let bezel = bezels ? GlanceEngine.bezelArt : nil
        return WallPicture.render(parts: parts, geometry: geometry, bezel: bezel, scale: max(1, min(4, scale)))
    }

    /// The board picture embedded for the studio (`app/Support/bezel.png`).
    static let bezelArt: Bitmap? = {
        guard let file = StudioEmbedded.file("img/bezel.png"), let data = Data(base64Encoded: file.base64, options: .ignoreUnknownCharacters) else { return nil }
        return try? Bitmap(png: data)
    }()

    // MARK: - Settings (engine queue)

    func setWallLocked(_ new: WallSettings?) {
        let old = wallState.settings
        let leaving = Set(old?.boardIDs ?? []).subtracting(new?.boardIDs ?? [])
        for id in leaving { unhookWallMember(id) }
        config.wall = new
        wallState.settings = new
        // Only requests that arrive from now on take a board.
        if old == nil {
            wallState.lastAttention = cockpitAttention
            wallState.requestWaiting = false
        }
        if new == nil {
            wallState.geometry = nil
            wallState.members = [:]
            wallState.deck.setScreens([])
            wallState.screenCache = [:]
            for c in controllers.values { c.deck.invalidate() }
        } else {
            rebuildWallGeometry(force: true)
            rebuildWallDeck()
        }
        if old?.boardIDs != new?.boardIDs || old?.spacingX != new?.spacingX || old?.spacingY != new?.spacingY || old?.sync != new?.sync {
            wallState.sync.reset()
        }
        save()
        emit(.settings)
        emit(.boards)
    }

    /// Loads the wall from the config at start (and when the config changes).
    func loadWallIfNeeded() {
        if wallState.settings == nil, let w = config.wall, !wallState.loaded {
            wallState.loaded = true
            wallState.settings = w
            wallState.lastAttention = cockpitAttention
            rebuildWallGeometry(force: true)
            rebuildWallDeck()
        }
        wallState.loaded = true
    }

    private func flipState(_ id: String) -> Bool {
        if let c = controllers[id] { return c.settings.flipped ?? c.info?.flags.contains(.flipped) ?? false }
        return config.boards[id]?.flipped ?? false
    }

    /// Rebuilds the geometry when the settings or a board's flip changed.
    func rebuildWallGeometry(force: Bool = false) {
        guard let s = wallState.settings else { return }
        let flips = Set(s.boardIDs.filter(flipState))
        guard force || flips != wallState.builtFlips || wallState.geometry == nil else { return }
        let g = WallGeometry(s.layout(flipped: flips))
        let changed = g != wallState.geometry
        wallState.builtFlips = flips
        wallState.geometry = g
        if changed {
            wallState.active = g
            for screen in wallState.deck.screens { (screen as? WallScreen)?.arrange(g) }
            wallState.sync.reset()
            emit(.boards)
        }
    }

    func rebuildWallDeck() {
        guard let s = wallState.settings, let g = wallState.geometry else { return }
        var ids = s.pageIDs
        if wallState.showAlign, !ids.contains(WallAlignScreen.pageID) { ids.append(WallAlignScreen.pageID) }
        if wallState.video != nil, !ids.contains(WallVideoScreen.pageID) { ids.append(WallVideoScreen.pageID) }
        let current = wallState.deck.current?.id
        var screens: [Screen] = []
        let env = ScreenEnvironment(cockpit: cockpit, system: system, mediaDirectory: config.mediaFolderURL, openURL: options.openURL)
        for id in ids {
            if let cached = wallState.screenCache[id] { screens.append(cached); continue }
            let made: WallScreen?
            switch id {
            case WallSettings.split:
                made = WallSplitScreen { [weak self] board, t, date in self?.wallMemberPicture(board, t, date) }
            case WallVideoScreen.pageID:
                made = wallState.video
            default:
                made = WallCatalog.factory(id)?.make(env)
            }
            guard let made else { continue }
            if let align = made as? WallAlignScreen {
                align.adjust = { [weak self] dx, dy in
                    guard let self else { return }
                    self.queue.async {
                        guard var s = self.wallState.settings else { return }
                        s.spacingX = ((s.spacingX + dx) * 10).rounded() / 10
                        s.spacingY = ((s.spacingY + dy) * 10).rounded() / 10
                        self.setWallLocked(s)
                    }
                }
                align.finish = { [weak self] in
                    guard let self else { return }
                    self.queue.async {
                        let next = self.wallState.settings?.pageIDs.first { $0 != WallSettings.split } ?? WallSettings.split
                        _ = self.showWallPageLocked(next, at: self.time)
                    }
                }
            }
            made.arrange(wallState.active ?? g)
            wallState.screenCache[id] = made
            screens.append(made)
        }
        // Pages no longer listed are dropped (and stop their players).
        for (id, screen) in wallState.screenCache where !ids.contains(id) {
            if let media = screen as? WallMediaScreen { media.stop() }
            wallState.screenCache[id] = nil
        }
        let deck = wallState.deck
        deck.showsOverlays = false
        deck.theme = GlanceConfig.theme(named: config.theme)
        deck.setScreens(screens)
        if let current, deck.show(current) {} else { deck.show(WallSettings.split) }
        deck.onEdgeSwipe = { [weak self] direction in self?.wallWrap(direction) ?? false }
        deck.invalidate()
    }

    /// A swipe past the last wall page goes round to the first.
    private func wallWrap(_ direction: Direction) -> Bool {
        let deck = wallState.deck
        guard deck.screens.count > 1 else { return false }
        let target = direction == .left ? deck.screens.first! : deck.screens.last!
        deck.show(target.id, at: time, sliding: direction)
        wallState.transitionUntil = time + 0.3
        emit(.boards)
        return true
    }

    @discardableResult
    func showWallPageLocked(_ requested: String, at t: Double) -> Bool {
        guard wallState.isActive else { return false }
        let deck = wallState.deck
        var id = requested
        if id == "next" || id == "prev" {
            guard !deck.screens.isEmpty else { return false }
            let i = (deck.index + (id == "next" ? 1 : -1) + deck.screens.count) % deck.screens.count
            id = deck.screens[i].id
        }
        if id == WallAlignScreen.pageID, !deck.screens.contains(where: { $0.id == id }) {
            wallState.showAlign = true
            rebuildWallDeck()
        }
        guard deck.screens.contains(where: { $0.id == id }) else { return false }
        if deck.current?.id == id { return true }
        wallState.resumePage = nil
        deck.show(id, at: t)
        wallState.transitionUntil = t + 0.3
        if id != WallSettings.split, wallParticipants().count < 2 { wallState.resumePage = id }
        emit(.boards)
        return true
    }

    // MARK: - Members


    /// Live wall members that take part in spanning pages now.
    func wallParticipants() -> [String] {
        guard let g = wallState.geometry else { return [] }
        return g.boards.filter { id in
            guard let c = controllers[id], c.status == .live else { return false }
            return !isWallPinned(id) && wallState.members[id]?.borrow == nil
        }
    }

    private var wallIsSpanning: Bool {
        wallState.isActive && (wallState.deck.current.map { $0.id != WallSettings.split } ?? false)
    }

    /// Hooks a member's link, deck and cockpit page up to the wall.
    private func hookWallMember(_ id: String, _ c: BoardController) {
        var m = wallState.members[id] ?? WallState.Member()
        if let link = c.link, m.hookedLink != ObjectIdentifier(link) {
            m.hookedLink = ObjectIdentifier(link)
            link.session.onFrameAcknowledged = { [weak self] at in self?.wallState.sync.acknowledged(id, at: at) }
        }
        if c.deck.onEdgeSwipe == nil {
            c.deck.onEdgeSwipe = { [weak self] direction in self?.wallEdgeSwipe(from: id, direction) ?? false }
        }
        if let cockpit = c.screenCache["cockpit"] as? CockpitScreen, cockpit.openSessionElsewhere == nil {
            cockpit.openSessionElsewhere = { [weak self] ref in self?.wallOpenCompanion(from: id, ref) ?? false }
        }
        wallState.members[id] = m
    }

    private func unhookWallMember(_ id: String) {
        wallState.members[id] = nil
        wallState.sync.drop(id)
        guard let c = controllers[id] else { return }
        c.link?.session.onFrameAcknowledged = nil
        c.deck.onEdgeSwipe = nil
        (c.screenCache["cockpit"] as? CockpitScreen)?.openSessionElsewhere = nil
        c.deck.invalidate()
    }

    /// A swipe past a board's first or last page moves the whole wall on.
    private func wallEdgeSwipe(from id: String, _ direction: Direction) -> Bool {
        guard wallState.isActive, !isWallPinned(id), wallState.arranging == nil, wallParticipants().count >= 2 else { return false }
        let deck = wallState.deck
        guard deck.screens.count > 1 else { return false }
        let i = deck.index
        let target = deck.screens[(i + (direction == .left ? 1 : -1) + deck.screens.count) % deck.screens.count]
        deck.show(target.id, at: time, sliding: direction)
        wallState.transitionUntil = time + 0.3
        emit(.boards)
        return true
    }

    /// A member's own picture for the split page: rendered now when the
    /// wall is drawing it, else its last frame.
    func wallMemberPicture(_ id: String, _ t: Double, _ date: Date) -> Bitmap? {
        guard let c = controllers[id] else { return nil }
        if wallState.drawing.contains(id) {
            let canvas = Canvas(width: Display.width, height: Display.height)
            c.deck.render(into: canvas, time: t, date: date)
            return canvas.bitmap
        }
        return c.status == .live || c.isVirtual ? c.latestFrame : nil
    }

    // MARK: - Ticking (engine queue)

    /// Runs every render tick before the boards render. Returns the boards
    /// the wall draws this tick (they do not render their own pages).
    func wallTick(_ t: Double, _ date: Date) -> Set<String> {
        if !wallState.loaded { loadWallIfNeeded() }
        if wallState.arranging != nil || t < wallState.identifyUntil { return arrangeTick(t, date) }
        if !wallState.arrangeScreens.isEmpty {
            wallState.arrangeScreens = [:]
            for c in controllers.values { c.deck.invalidate() }
        }
        guard wallState.isActive, let g = wallState.geometry else { return [] }
        rebuildWallGeometry()
        for id in g.boards { if let c = controllers[id] { hookWallMember(id, c) } }
        wallBorrows(t)
        wallAttention(t)

        // Too few boards for a spanning page: each shows its own until they are back.
        let participants = wallParticipants()
        let deck = wallState.deck
        let active = arrangeForParticipants(participants, g)
        if participants.count < 2, wallIsSpanning {
            wallState.resumePage = deck.current?.id
            deck.show(WallSettings.split)
            emit(.boards)
        } else if participants.count >= 2, let resume = wallState.resumePage, deck.current?.id == WallSettings.split {
            wallState.resumePage = nil
            deck.show(resume, at: t)
            wallState.transitionUntil = t + 0.3
            emit(.boards)
        }
        if wallState.showAlign, deck.current?.id != WallAlignScreen.pageID, t > wallState.transitionUntil {
            wallState.showAlign = false
            rebuildWallDeck()
        }

        let alerting = wallState.alert.map { t - $0.start < WallState.Alert.duration } ?? false
        if !alerting { wallState.alert = nil }
        let composing = wallIsSpanning || t < wallState.transitionUntil || alerting
        let driven: Set<String> = composing ? Set(participants) : []
        // Boards the wall stops drawing repaint their own page.
        for id in wallState.drawing.subtracting(driven) {
            controllers[id]?.deck.invalidate()
            wallState.sync.drop(id)
        }
        wallState.drawing = driven
        guard !driven.isEmpty else { return [] }

        // Long presses fire from render ticks while a finger is down.
        if wallIsSpanning, driven.contains(where: { controllers[$0]?.touchHeld == true }), t - wallState.lastHeldTick >= 0.05 {
            wallState.lastHeldTick = t
            deck.invalidate()
        }
        var wants = deck.needsFrame(at: t)
        if alerting, t - wallState.lastFrameTime >= 1.0 / 15 { wants = true }
        if !wallIsSpanning, driven.contains(where: { controllers[$0]?.deck.needsFrame(at: t) == true }) { wants = true }
        if wallState.attentionShown != wallMarkerCount { wants = true }
        guard wants else { return driven }

        // Step-keeping: frame N+1 only once every board has drawn frame N.
        if !wallState.sync.ready(at: t) {
            markQuietBoards()
            if !wallState.sync.ready(at: t) { return driven }
        }
        renderWall(t, date, active, boards: participants.filter(driven.contains))
        return driven
    }

    /// Lays the wall pages out over the boards taking part: with one lent
    /// out or unplugged, the pages fit the others (its place stays a hole).
    private func arrangeForParticipants(_ participants: [String], _ g: WallGeometry) -> WallGeometry {
        let ids = Set(participants)
        let a: WallGeometry
        if participants.count < 2 || ids.count == g.boards.count {
            a = g
        } else {
            let layout = WallLayout(slots: g.layout.slots.filter { ids.contains($0.board) }, spacingX: g.layout.spacingX, spacingY: g.layout.spacingY)
            a = WallGeometry(layout, outline: g.outline)
        }
        if a != wallState.active {
            wallState.active = a
            for screen in wallState.deck.screens { (screen as? WallScreen)?.arrange(a) }
            wallState.deck.invalidate()
        }
        return a
    }

    /// Boards that took their part but had nothing to send (the encoder found
    /// no change) never acknowledge: count them as having drawn it.
    private func markQuietBoards() {
        for id in wallState.sync.waitingFor {
            guard let c = controllers[id], c.sentVersion == c.frameVersion, let link = c.link, !link.session.isFrameInFlight else { continue }
            wallState.sync.markDrawn(id)
        }
    }

    private var wallMarkerCount: Int {
        cockpitAttention + (wallState.geometry?.boards.reduce(0) { $0 + (controllers[$1]?.agentPending ?? 0) } ?? 0)
    }

    private func renderWall(_ t: Double, _ date: Date, _ g: WallGeometry, boards: [String]) {
        let canvas = Canvas(width: g.width, height: g.height)
        let deck = wallState.deck
        deck.theme = GlanceConfig.theme(named: config.theme)
        deck.render(into: canvas, time: t, date: date)
        let context = RenderContext(time: t, date: date, theme: deck.theme, attention: wallMarkerCount)
        if wallIsSpanning { drawWallChrome(canvas, context, g) }
        if let alert = wallState.alert { drawAlert(canvas, context, g, alert) }
        wallState.attentionShown = wallMarkerCount
        wallState.lastFrameTime = t
        let picture = canvas.bitmap
        wallState.frame = picture
        let aligned = wallState.settings?.sync == .aligned
        let holds = wallState.sync.begin(at: t, boards: boards, aligned: aligned)
        for id in boards {
            guard let part = g.cut(picture, for: id) else { continue }
            let hold = holds[id] ?? 0
            if hold < 0.002 {
                releasePart(id, part)
            } else {
                queue.preciseAsyncAfter(deadline: .now() + hold) { [weak self] in self?.releasePart(id, part) }
            }
        }
    }

    /// Hands a board its part of the wall frame.
    private func releasePart(_ id: String, _ part: Bitmap) {
        guard let c = controllers[id], wallState.drawing.contains(id) else {
            wallState.sync.drop(id)
            return
        }
        let changed = c.latestFrame.map { $0.pixels != part.pixels } ?? true
        if changed {
            c.latestFrame = part
            c.frameVersion += 1
            publishFrame(c)
        }
        wallState.sync.released(id, at: time, changed: changed)
    }

    /// The "needs you" marker once, on the top-right board, and the page
    /// dots on the middle board.
    private func drawWallChrome(_ canvas: Canvas, _ context: RenderContext, _ g: WallGeometry) {
        let theme = context.theme
        if context.attention > 0, let r = wallMarkerBoard(g).flatMap({ g.screens[$0] }) {
            let marker = Canvas(Bitmap(width: Display.width, height: Display.height, fill: .clear))
            HUD.attentionMarker(marker, context, count: context.attention)
            let area = Rect(Display.width - 60, 0, 60, 34)
            canvas.draw(marker.bitmap.cropped(area), at: Point(r.x + area.x, r.y + area.y))
        }
        let deck = wallState.deck
        let order = g.boards.compactMap { g.screens[$0] }
        guard deck.screens.count > 1, !order.isEmpty else { return }
        let host = order[order.count / 2]
        let spacing = 8
        var x = host.midX - (deck.screens.count - 1) * spacing / 2
        for i in deck.screens.indices {
            let on = i == deck.index
            canvas.fill(Rect(x - (on ? 3 : 1), host.maxY - 4, on ? 6 : 2, 2), on ? theme.accent : theme.textDim.faded(0.7))
            x += spacing
        }
    }

    /// The board that carries the wall's "needs you" marker: top row, right.
    private func wallMarkerBoard(_ g: WallGeometry) -> String? {
        let live = Set(wallParticipants())
        return g.boards.filter { live.contains($0) && g.slot($0)?.row == 0 }.max { (g.screens[$0]?.x ?? 0) < (g.screens[$1]?.x ?? 0) }
    }

    /// A warning light that runs outward along the top and bottom edges of
    /// every board from the one showing the request, twice.
    private func drawAlert(_ canvas: Canvas, _ context: RenderContext, _ g: WallGeometry, _ alert: WallState.Alert) {
        let theme = context.theme
        let p = (context.time - alert.start) / WallState.Alert.duration
        guard p >= 0, p < 1 else { return }
        let pass = (p * 2).truncatingRemainder(dividingBy: 1)
        let reach = Double(g.width)
        let d = Int(pass * reach)
        let length = 120
        for band in WallKit.rowBands(g) {
            for y in [band.y, band.maxY - 4] {
                for head in [alert.originX + d, alert.originX - d] {
                    let dir = head >= alert.originX ? 1 : -1
                    for k in 0..<4 {
                        let a = head - dir * k * length / 4
                        let b = head - dir * (k + 1) * length / 4
                        let r = Rect(min(a, b), y, abs(a - b), 4)
                        canvas.fill(r, theme.warn.faded(1 - Double(k) * 0.24))
                    }
                }
            }
        }
    }

    // MARK: - Touch

    /// Touches on boards the wall is drawing go to the wall page, in wall
    /// coordinates; while arranging, every touch is a tap on the arrange
    /// page. Returns true when the wall used the touch.
    func wallHandleTouch(_ c: BoardController, _ event: TouchEvent) -> Bool {
        // A board of the wall is remembered from its first touch, also one that
        // lands before the wall's first tick has hooked it up.
        if wallState.settings?.boardIDs.contains(c.id) == true {
            wallState.members[c.id, default: WallState.Member()].lastTouch = event.time
        }
        if wallState.arranging != nil || event.time < wallState.identifyUntil {
            arrangeTouch(c, event)
            return true
        }
        guard wallIsSpanning, wallState.drawing.contains(c.id), let g = wallState.active ?? wallState.geometry, let p = g.toWall(c.id, event.point) else { return false }
        // The "needs you" marker: the touch is the marker's, not the page's.
        if event.phase == .down {
            wallState.markerTouch = wallMarkerBoard(g) == c.id && wallMarkerCount > 0 && Rect(Display.width - 52, 0, 52, 34).contains(event.point)
        }
        if wallState.markerTouch {
            if event.phase == .up {
                wallState.markerTouch = false
                wallAttentionTapped(on: c)
            }
            return true
        }
        let deck = wallState.deck
        let before = deck.index
        deck.handle(TouchEvent(event.phase, p, time: event.time))
        if deck.index != before {
            wallState.transitionUntil = event.time + 0.3
            emit(.boards)
        }
        return true
    }

    /// The marker on a spanning wall was tapped: that board leaves the wall
    /// page and shows what is waiting.
    private func wallAttentionTapped(on c: BoardController) {
        let t = time
        if cockpitAttention > 0, let screen = c.screenCache["cockpit"] as? CockpitScreen, c.deck.screens.contains(where: { $0 === screen }) {
            lend(c, as: .prompt, at: t)
            c.deck.show("cockpit", at: t)
            _ = screen.showNextAttention()
        } else {
            lend(c, as: .prompt, at: t)
            c.deck.show(AgentFeedScreen.screenID, at: t)
        }
        c.deck.invalidate()
        emit(.boards)
    }
}
