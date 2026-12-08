import Foundation
import GlanceCockpit
import GlanceCore

/// The agent cockpit page (id `cockpit`): every session at a glance, and
/// from there session details, permission and question prompts, quick
/// replies and stop. All of it lives inside this one deck page as a stack
/// of panes, so horizontal swipes keep changing pages.
///
/// Drive it on one serial queue (`draw`, `handle`, `setPressed`,
/// `showNextAttention`). Control calls run in the background; their results
/// show as a banner and are folded in on the next frame.
public final class CockpitScreen: Screen {
    public let id = "cockpit"
    public let title = "AGENTS"
    let nav: CockpitNavigator

    /// - Parameters:
    ///   - store: live (or sample) cockpit state and controls.
    ///   - openURL: opens `opencode://` deep links on the Mac; nil hides
    ///     the "on Mac" actions.
    ///   - replies: where quick replies come from; defaults to
    ///     `~/.config/glance/replies.json` (or the built-in set).
    public convenience init(store: CockpitStore, openURL: ((URL) -> Void)? = nil, replies: (() -> [QuickReply])? = nil) {
        let config = replies.map { load in CockpitConfigSource { ([], load()) } } ?? CockpitConfigSource.standard()
        self.init(store: store, openURL: openURL, config: config)
    }

    init(store: CockpitStore, openURL: ((URL) -> Void)?, config: CockpitConfigSource) {
        nav = CockpitNavigator(store: store, openURL: openURL, config: config)
        nav.setRoot(OverviewPane(nav: nav))
    }

    public convenience init(environment: ScreenEnvironment) {
        self.init(store: environment.cockpit, openURL: environment.openURL)
    }

    public var framesPerSecond: Int { nav.framesPerSecond }

    public func draw(_ canvas: Canvas, _ context: RenderContext) { nav.draw(canvas, context) }

    public func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool { nav.handle(gesture, context) }

    public func setPressed(_ point: Point?) { nav.pressed = point }

    /// Opens the oldest pending permission request or question over the
    /// session list (what the deck's "needs you" marker should do after
    /// showing this page). Returns false, and changes nothing, when nothing
    /// is waiting.
    @discardableResult
    public func showNextAttention() -> Bool { nav.openOldestAttention() }

    /// Opens the request that arrived last (a wall shows a new one on a free board).
    @discardableResult
    public func showNewestAttention() -> Bool {
        guard let item = nav.store.state.attention.last else { return false }
        nav.popToRoot()
        nav.push(nav.pane(for: item))
        return true
    }

    /// Opens one session's detail over the list. Returns false if the store
    /// does not know it.
    @discardableResult
    public func showSession(_ ref: SessionRef) -> Bool {
        guard nav.store.state.session(ref) != nil else { return false }
        nav.popToRoot()
        nav.push(SessionDetailPane(nav: nav, ref: ref))
        return true
    }

    /// Back to the session list (e.g. when the board goes idle).
    public func showOverview() { nav.popToRoot() }

    /// Asked when a session row on the list is tapped. Return true when the
    /// session was opened somewhere else (a wall opens it on the next
    /// board), so this list stays put; nil or false opens it here.
    public var openSessionElsewhere: ((SessionRef) -> Bool)? {
        get { nav.openElsewhere }
        set { nav.openElsewhere = newValue }
    }

    /// True when nothing is open over the session list.
    public var isShowingOverview: Bool { nav.stack.count <= 1 }

    /// The session whose detail is on top, if any.
    public var shownSession: SessionRef? { (nav.top as? SessionDetailPane)?.ref }

    /// True while a permission request or question is open.
    public var isAnswering: Bool { nav.top is PermissionPane || nav.top is QuestionPane }

    var overview: OverviewPane? { nav.stack.first as? OverviewPane }
}

/// The launcher page (id `launch`): presets as big tiles; tap, confirm,
/// and the new session's detail is one tap away.
public final class LauncherScreen: Screen {
    public let id = "launch"
    public let title = "LAUNCH"
    let nav: CockpitNavigator

    /// - Parameters:
    ///   - presets: defaults to `~/.config/glance/presets.json`, re-read
    ///     every few seconds.
    public convenience init(store: CockpitStore, openURL: ((URL) -> Void)? = nil, presets: (() -> [Preset])? = nil) {
        let config = presets.map { load in
            CockpitConfigSource { (load(), CockpitConfig.standard().replies) }
        } ?? CockpitConfigSource.standard()
        self.init(store: store, openURL: openURL, config: config)
    }

    init(store: CockpitStore, openURL: ((URL) -> Void)?, config: CockpitConfigSource) {
        nav = CockpitNavigator(store: store, openURL: openURL, config: config)
        nav.setRoot(LauncherPane(nav: nav))
    }

    public convenience init(environment: ScreenEnvironment) {
        self.init(store: environment.cockpit, openURL: environment.openURL)
    }

    public var framesPerSecond: Int { nav.framesPerSecond }

    public func draw(_ canvas: Canvas, _ context: RenderContext) { nav.draw(canvas, context) }

    public func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool { nav.handle(gesture, context) }

    public func setPressed(_ point: Point?) { nav.pressed = point }

    var launcher: LauncherPane? { nav.stack.first as? LauncherPane }
}
