import Foundation
import GlanceCockpit
import GlanceCore

/// Sample stores and screens in every state, for the gallery, screenshots
/// and tests. All of them start from `CockpitStore.sample()` (frozen at its
/// canonical moment) unless they need something the sample does not have.
enum CockpitSamples {
    static let presets: [Preset] = [
        Preset(name: "Fix CI", host: "buildbox", directory: "/srv/infra", agent: "build", model: "openai/gpt-6.2-sol",
               prompt: "CI is red on main. Find out why and fix it."),
        Preset(name: "Review PR", host: "studio", directory: "/Users/sam/code/glance", agent: "plan", model: "anthropic/claude-opus-5.5",
               prompt: "Review the open PR for correctness and leave notes."),
        Preset(name: "Explore", host: "studio", directory: "/Users/sam/code/billing-api", agent: "explore"),
        Preset(name: "Bench nightly", host: "laptop", directory: "/Users/sam/code/ml-pipeline", agent: "build",
               prompt: "Run the nightly benchmarks and compare with last week."),
        Preset(name: "Docs pass", host: "buildbox", directory: "/srv/docs", agent: "build", model: "anthropic/claude-sonnet-5.5",
               prompt: "Proofread the docs folder and fix broken links."),
    ]

    static let openURL: (URL) -> Void = { _ in }

    static func ref(_ host: String, _ id: String) -> SessionRef { SessionRef(host: host, id: id) }

    /// The sample with every host connected (no trouble in the footer).
    static func healthyStore() -> CockpitStore {
        let store = CockpitStore.sample()
        store.update { state in
            for i in state.hosts.indices { state.hosts[i].connection = .live }
        }
        return store
    }

    static func emptyStore() -> CockpitStore {
        CockpitStore(hosts: [
            HostState(id: "local", name: "Studio", isLocal: true, connection: .live),
            HostState(id: "buildbox", name: "Buildbox", connection: .live),
            HostState(id: "laptop", name: "Laptop", connection: .connecting),
        ])
    }

    static func screen(_ store: CockpitStore = CockpitStore.sample(), openURL: ((URL) -> Void)? = openURL) -> CockpitScreen {
        CockpitScreen(store: store, openURL: openURL, config: CockpitConfigSource(presets: presets))
    }

    static func launcher(_ store: CockpitStore = CockpitStore.sample(), presets: [Preset] = presets) -> LauncherScreen {
        LauncherScreen(store: store, openURL: openURL, config: CockpitConfigSource(presets: presets))
    }

    static func detail(_ ref: SessionRef, store: CockpitStore = CockpitStore.sample()) -> CockpitScreen {
        let screen = screen(store)
        screen.showSession(ref)
        return screen
    }

    /// Replaces the website session's chart question with `field`.
    static func question(_ fields: [FormField], chosen: [String] = []) -> CockpitScreen {
        let store = CockpitStore.sample()
        let target = ref("studio", "ses_web01")
        store.update { state in
            guard var session = state.sessions[target], let old = session.questions.first else { return }
            let form = FormInfo(id: old.id, sessionID: target.id, title: "Questions", metadata: ["kind": "question"], fields: fields)
            session.questions = [PendingQuestion(form: form, host: target.host, askedAt: old.askedAt)]
            state.sessions[target] = session
        }
        let screen = screen(store)
        guard let item = store.state.attention.first(where: { $0.session == target }) else { return screen }
        screen.nav.push(screen.nav.pane(for: item))
        if let pane = screen.nav.top as? QuestionPane {
            for value in chosen { pane.toggle(value) }
        }
        return screen
    }

    static let multiField = FormField(
        key: "q0", type: "multiselect", title: "Checks",
        description: "Which checks should run before every push?",
        options: [
            FormOption(value: "lint", description: "swift-format, strict"),
            FormOption(value: "unit", label: "Unit tests", description: "about 40 s"),
            FormOption(value: "snapshot", label: "Snapshots", description: "renders every screen"),
            FormOption(value: "fuzz", label: "Fuzz protocol", description: "2 min budget"),
            FormOption(value: "size", label: "Binary size", description: "fail above 4 MB"),
            FormOption(value: "license", label: "License scan"),
        ])

    static let typingField = FormField(
        key: "q0", type: "string", title: "Branch name",
        description: "What should I call the release branch? It must match the release tooling's pattern.")

    // MARK: Gallery

    static let entries: [Gallery.Entry] = [
        Gallery.Entry("cockpit", "Agent cockpit: every session, most urgent first, fleet summary") { screen(healthyStore()) },
        Gallery.Entry("cockpit-hosts", "Cockpit with two hosts down (fine print in the footer)") { screen() },
        Gallery.Entry("cockpit-scrolled", "Cockpit scrolled to the end of the list") {
            let s = screen()
            let overview = s.overview!
            overview.refresh(s.nav.store.state)
            _ = overview.scroll(by: 100)
            return s
        },
        Gallery.Entry("cockpit-empty", "Cockpit with no sessions yet") { screen(emptyStore()) },
        Gallery.Entry("cockpit-detail", "Session detail: running, with a subagent") { detail(ref("studio", "ses_glance01")) },
        Gallery.Entry("cockpit-detail-busy", "Session detail: running a long shell command") { detail(ref("buildbox", "ses_ml01")) },
        Gallery.Entry("cockpit-detail-idle", "Session detail: idle (interrupted)") { detail(ref("studio", "ses_notes01")) },
        Gallery.Entry("cockpit-detail-failed", "Session detail: failed run") { detail(ref("buildbox", "ses_docs01")) },
        Gallery.Entry("cockpit-detail-child", "Session detail: a subagent, with a way to its parent") { detail(ref("studio", "ses_glance02")) },
        Gallery.Entry("cockpit-stop", "Stop confirmation over a running session") {
            let s = detail(ref("studio", "ses_glance01"))
            (s.nav.top as? SessionDetailPane)?.requestStop()
            return s
        },
        Gallery.Entry("cockpit-permission", "Permission prompt: shell command, allow / always / deny") {
            let s = screen()
            s.showNextAttention()
            return s
        },
        Gallery.Entry("cockpit-question", "Question prompt: single choice, one selected") {
            let s = screen()
            let state = s.nav.store.state
            if let q = state.pendingQuestions.first {
                s.nav.push(s.nav.pane(for: .question(q)))
                (s.nav.top as? QuestionPane)?.toggle(q.fields.first?.options?.first?.value ?? "")
            }
            return s
        },
        Gallery.Entry("cockpit-question-multi", "Question prompt: multi-select, six options paged") {
            question([multiField], chosen: ["unit", "snapshot"])
        },
        Gallery.Entry("cockpit-question-typing", "Question that needs typing: open on the Mac or dismiss") {
            question([typingField])
        },
        Gallery.Entry("cockpit-replies", "Quick replies for a running session") {
            let s = detail(ref("studio", "ses_glance01"))
            s.nav.push(QuickReplyPane(nav: s.nav, ref: ref("studio", "ses_glance01")))
            return s
        },
        Gallery.Entry("cockpit-sent", "Result banner after a quick reply") {
            let s = detail(ref("studio", "ses_glance01"))
            s.nav.actions.show(CockpitToast(kind: .ok, text: "Steered: Run the tests"))
            return s
        },
        Gallery.Entry("launch", "Launcher: presets as tiles (two pages)") { launcher() },
        Gallery.Entry("launch-empty", "Launcher with no presets configured") { launcher(presets: []) },
        Gallery.Entry("launch-confirm", "Launcher: confirm a preset before it starts") {
            let s = launcher()
            s.launcher?.stage(sheet: .confirm(presets[0]))
            return s
        },
        Gallery.Entry("launch-busy", "Launcher while a session is being created") {
            let s = launcher()
            s.launcher?.stage(sheet: nil, launching: presets[1].name)
            s.nav.actions.show(CockpitToast(kind: .busy, text: "Launching Review PR"))
            return s
        },
        Gallery.Entry("launch-done", "Launcher: launched, offer to open it") {
            let s = launcher()
            s.launcher?.stage(sheet: .launched(presets[1], ref("studio", "ses_new_00001")))
            return s
        },
        Gallery.Entry("launch-error", "Launcher: launch failed (host offline)") {
            let s = launcher()
            s.launcher?.stage(sheet: .failed(presets[3], "Host offline: laptop is not connected (connection refused)."))
            return s
        },
    ]
}
