import Foundation
import GlanceCockpit
import GlanceCore

// The plumbing shared by the cockpit pages: a stack of full-screen panes
// inside one deck page, an async action runner whose results come back on the
// drawing queue, and the configuration sources (presets, quick replies).

/// One full-screen view inside a cockpit page (overview, session detail,
/// permission prompt, ...). Panes are pushed onto a `CockpitNavigator`; the
/// page draws and feeds the top one.
class CockpitPane {
    unowned let nav: CockpitNavigator

    init(nav: CockpitNavigator) { self.nav = nav }

    /// How often this pane wants redrawing; 0 means only on changes.
    func framesPerSecond(_ state: CockpitState) -> Int { 0 }

    /// Called before drawing with the newest state. A pane whose subject is
    /// gone (answered elsewhere, session deleted) moves the stack on here.
    func refresh(_ state: CockpitState) {}

    func draw(_ canvas: Canvas, _ context: RenderContext, _ state: CockpitState) {}

    func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool { false }

    /// Whether `rect` is under the finger right now (for pressed buttons).
    func isPressed(_ rect: Rect) -> Bool { nav.pressed.map(rect.contains) ?? false }
}

/// Short-lived result banner shown at the top of a cockpit page.
struct CockpitToast: Equatable {
    enum Kind: Equatable { case busy, ok, failed }
    var kind: Kind
    var text: String
    /// Deck time when it was first drawn; nil until then.
    var shownAt: Double?

    var tone: HUD.Tone {
        switch kind {
        case .busy: return .accent
        case .ok: return .ok
        case .failed: return .danger
        }
    }

    var icon: String {
        switch kind {
        case .busy: return "retrying"
        case .ok: return "done"
        case .failed: return "failed"
        }
    }
}

/// Runs store control calls off the drawing queue and hands their results
/// back to it. The drawing queue calls `drain` before every frame; follow-up
/// work (advance to the next request, open the new session) runs there, so
/// panes never touch the stack from another thread.
final class CockpitActions: @unchecked Sendable {
    private let lock = NSLock()
    private var toastValue: CockpitToast?
    private var completions: [() -> Void] = []
    private var running = 0
    private var tasks: [Task<Void, Never>] = []

    /// How long a result banner stays up.
    static let resultTime = 2.4

    var isBusy: Bool { lock.locked { running > 0 } }

    var toast: CockpitToast? { lock.locked { toastValue } }

    /// Starts `work`. `busy` is shown while it runs (nil: no banner), `done`
    /// after it succeeds.
    /// `onSuccess` and `onFailure` run later on the drawing queue (in `drain`).
    func run(
        busy: String?, done: String?,
        _ work: @escaping @Sendable () async throws -> Void,
        onSuccess: (() -> Void)? = nil,
        onFailure: ((CockpitError) -> Void)? = nil
    ) {
        lock.locked {
            running += 1
            if let busy { toastValue = CockpitToast(kind: .busy, text: busy) }
        }
        let finish: @Sendable (CockpitError?) -> Void = { [weak self] error in
            guard let self else { return }
            self.lock.locked {
                self.running -= 1
                if let error {
                    self.toastValue = CockpitToast(kind: .failed, text: error.label)
                    if let onFailure { self.completions.append { onFailure(error) } }
                } else {
                    self.toastValue = done.map { CockpitToast(kind: .ok, text: $0) }
                    if let onSuccess { self.completions.append(onSuccess) }
                }
            }
        }
        let task = Task.detached {
            do {
                try await work()
                finish(nil)
            } catch {
                finish(CockpitError.from(error))
            }
        }
        lock.locked { tasks.append(task) }
    }

    /// Shows a banner without running anything.
    func show(_ toast: CockpitToast) { lock.locked { toastValue = toast } }

    /// Runs finished follow-ups and expires old banners. Call on the drawing
    /// queue before each frame and before each gesture.
    func drain(time: Double) {
        let pending: [() -> Void] = lock.locked {
            defer { completions.removeAll() }
            if var toast = toastValue {
                if toast.shownAt == nil {
                    toast.shownAt = time
                    toastValue = toast
                } else if toast.kind != .busy, let shown = toast.shownAt, time - shown > CockpitActions.resultTime {
                    toastValue = nil
                }
            }
            return completions
        }
        for completion in pending { completion() }
    }

    /// Waits for every action started so far (tests).
    func settle() async {
        let all = lock.locked { tasks }
        for task in all { await task.value }
    }
}

/// Where presets and quick replies come from. Re-read every few seconds so
/// edits to the config files show up without a restart, but never on every
/// frame.
final class CockpitConfigSource {
    private let load: () -> (presets: [Preset], replies: [QuickReply])
    private var cached: (presets: [Preset], replies: [QuickReply])?
    private var loadedAt = -Double.infinity
    static let reloadInterval = 10.0

    init(_ load: @escaping () -> (presets: [Preset], replies: [QuickReply])) { self.load = load }

    /// Fixed lists (gallery, tests).
    convenience init(presets: [Preset], replies: [QuickReply] = QuickReply.defaults) {
        self.init { (presets, replies) }
    }

    /// `~/.config/glance/presets.json` and `replies.json`.
    static func standard() -> CockpitConfigSource {
        CockpitConfigSource {
            let config = CockpitConfig.standard()
            return (config.presets, config.replies)
        }
    }

    func current(at time: Double) -> (presets: [Preset], replies: [QuickReply]) {
        if let cached, time - loadedAt < CockpitConfigSource.reloadInterval, time >= loadedAt { return cached }
        let fresh = load()
        cached = fresh
        loadedAt = time
        return fresh
    }
}

/// A stack of panes inside one deck page, plus what they share.
final class CockpitNavigator {
    let store: CockpitStore
    let openURL: ((URL) -> Void)?
    let config: CockpitConfigSource
    let actions = CockpitActions()
    private(set) var stack: [CockpitPane] = []
    /// The point held down right now, for pressed-button feedback.
    var pressed: Point?
    /// Deck time of the last frame or gesture.
    private(set) var time: Double = 0
    /// Opens a tapped session somewhere else (see `CockpitScreen.openSessionElsewhere`).
    var openElsewhere: ((SessionRef) -> Bool)?

    init(store: CockpitStore, openURL: ((URL) -> Void)?, config: CockpitConfigSource) {
        self.store = store
        self.openURL = openURL
        self.config = config
    }

    var top: CockpitPane? { stack.last }

    func setRoot(_ pane: CockpitPane) { stack = [pane] }

    func push(_ pane: CockpitPane) { stack.append(pane) }

    func pop() {
        if stack.count > 1 { stack.removeLast() }
    }

    /// Replaces the top pane (e.g. the next permission after this one).
    func replaceTop(with pane: CockpitPane) {
        if stack.count > 1 { stack.removeLast() }
        stack.append(pane)
    }

    func popToRoot() {
        if let root = stack.first { stack = [root] }
    }

    /// Removes `pane` wherever it is (it may no longer be on top).
    func remove(_ pane: CockpitPane) {
        guard stack.count > 1, let index = stack.lastIndex(where: { $0 === pane }), index > 0 else { return }
        stack.remove(at: index)
    }

    /// A pane that answers `item`.
    func pane(for item: AttentionItem) -> CockpitPane {
        switch item {
        case .permission(let p): return PermissionPane(nav: self, permission: p)
        case .question(let q): return QuestionPane(nav: self, question: q)
        }
    }

    /// Opens the oldest pending request on top of the root. Returns false
    /// when nothing is waiting.
    @discardableResult
    func openOldestAttention() -> Bool {
        guard let item = store.state.attention.first else { return false }
        popToRoot()
        push(pane(for: item))
        return true
    }

    /// After answering `pane`'s request: show the next pending one in its
    /// place, or close it.
    func advance(from pane: CockpitPane, answered id: String) {
        guard stack.contains(where: { $0 === pane }) else { return }
        let next = store.state.attention.first { $0.id != id }
        if let next, stack.last === pane {
            replaceTop(with: self.pane(for: next))
        } else {
            remove(pane)
        }
    }

    /// Whether `ref` can be brought to the front on the computer: the engine
    /// gives a way to open links and the session's agent has one.
    func canOpen(_ ref: SessionRef) -> Bool {
        openURL != nil && (store.state.session(ref)?.capabilities.contains(.openOnHost) ?? true)
    }

    /// The deep link that brings a session to the front in OpenCode.
    static func deepLink(_ ref: SessionRef) -> URL? {
        URL(string: "opencode://session/\(ref.id)")
    }

    // MARK: Driving

    var framesPerSecond: Int {
        let state = store.state
        var fps = top?.framesPerSecond(state) ?? 0
        if let toast = actions.toast {
            fps = max(fps, toast.kind == .busy ? 8 : 4)
        }
        return fps
    }

    func draw(_ canvas: Canvas, _ context: RenderContext) {
        time = context.time
        actions.drain(time: context.time)
        var state = store.state
        // Let panes whose subject vanished move on; bounded in case two keep
        // handing over to each other.
        for _ in 0..<4 {
            guard let pane = top else { break }
            pane.refresh(state)
            if top === pane { break }
            state = store.state
        }
        top?.draw(canvas, context, state)
        drawToast(canvas, context)
    }

    func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        time = context.time
        actions.drain(time: context.time)
        // Tapping a result banner dismisses it.
        if case .tap(let point) = gesture, let toast = actions.toast, toast.kind != .busy, CockpitNavigator.toastRect.contains(point) {
            actions.show(CockpitToast(kind: toast.kind, text: toast.text, shownAt: -1000))
            actions.drain(time: context.time)
            return true
        }
        return top?.handle(gesture, context) ?? false
    }

    static let toastRect = Rect(6, 25, 308, 32)

    private func drawToast(_ canvas: Canvas, _ context: RenderContext) {
        guard let toast = actions.toast else { return }
        var text = toast.text
        if toast.kind == .busy {
            // A crawling ellipsis says "still working" without a spinner.
            text += String(repeating: ".", count: Int(context.time * 3) % 4)
        }
        HUD.toast(canvas, context, CockpitNavigator.toastRect, text: text, icon: toast.icon, tone: toast.tone)
    }
}

extension NSLock {
    @discardableResult
    func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
