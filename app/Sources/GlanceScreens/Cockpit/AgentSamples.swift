import Foundation
import GlanceCockpit
import GlanceCore

/// Gallery samples with Claude Code and Codex sessions (reported through
/// hooks) next to the OpenCode sample fleet. They go through the real
/// `AgentHub`, so what shows is what the hooks would produce.
enum AgentSamples {
    /// Keeps the sample hubs alive (their hosts' backends hold them weakly).
    private final class Keep: @unchecked Sendable {
        let lock = NSLock()
        var hubs: [AgentHub] = []
    }
    private static let keep = Keep()

    static let claudeRun = "8f3c1e02-claude-run"
    static let claudeAsk = "2b7d90aa-claude-ask"
    static let claudeQuestion = "51e0c3d4-claude-question"
    static let codexRun = "019a4c1e-codex-run"
    static let codexAsk = "019a4c77-codex-ask"
    static let codexTerminal = "019a4d02-codex-terminal"

    /// The OpenCode sample fleet plus six hook sessions in every state.
    static func store() -> (CockpitStore, AgentHub) {
        let store = CockpitSamples.healthyStore()
        var options = AgentHub.Options()
        options.sweepInterval = 1e6  // frozen in time: nothing ages out
        let hub = AgentHub(store: store, options: options, clock: { [weak store] in store?.state.now ?? Date() })
        hub.audience = { true }
        hub.localMachine = "studio"
        keep.lock.lock(); keep.hubs.append(hub); keep.lock.unlock()
        let now = store.state.now.timeIntervalSince1970

        func send(_ kind: AgentKind, _ session: String, _ event: AgentReport.Event, ago: Double, _ fill: (inout AgentReport) -> Void = { _ in }) {
            var r = AgentReport(agent: kind, session: session, event: event)
            r.at = now - ago
            fill(&r)
            hub.report(r)
        }
        func bash(_ command: String) -> JSONValue { .object(["command": .string(command)]) }

        // Claude Code, running a shell command, with dollars from its transcript.
        send(.claude, claudeRun, .start, ago: 610) { $0.directory = "/Users/sam/code/billing-api"; $0.model = "claude-sonnet-5" }
        send(.claude, claudeRun, .prompt, ago: 600) { $0.prompt = "Move the webhook retries onto the job queue" }
        send(.claude, claudeRun, .tool, ago: 9) {
            $0.tool = .init(name: "Bash", id: "toolu_01", input: bash("swift test --filter WebhookRetryTests"))
            $0.cost = 0.83
            $0.title = "Webhook retries on the job queue"
            $0.tokens = .init(input: 41_200, output: 6_900, cacheRead: 812_000, cumulative: true)
        }

        // Claude Code asking for permission, with an "always" rule on offer.
        send(.claude, claudeAsk, .start, ago: 300) { $0.directory = "/Users/sam/code/glance"; $0.model = "claude-opus-5.5" }
        send(.claude, claudeAsk, .prompt, ago: 290) { $0.prompt = "Bump the firmware version and tag a release" }
        send(.claude, claudeAsk, .permission, ago: 14) {
            $0.permission = .init(action: "Bash", input: bash("git push origin v0.9.0"), always: ["Bash(git push:*)"])
            $0.wait = true
            $0.timeout = 600
            $0.cost = 0.31
        }

        // Claude Code asking a question (AskUserQuestion).
        send(.claude, claudeQuestion, .start, ago: 200) { $0.directory = "/Users/sam/code/site"; $0.model = "claude-haiku-5" }
        send(.claude, claudeQuestion, .prompt, ago: 190) { $0.prompt = "Pick an accent colour for the landing page" }
        send(.claude, claudeQuestion, .question, ago: 40) {
            $0.question = .init(questions: [.init(
                question: "Which accent colour should the landing page use?", header: "Accent",
                options: [.init(label: "Teal", description: "matches the app icon"), .init(label: "Amber"), .init(label: "Violet")])])
            $0.wait = true
            $0.timeout = 600
        }

        // Codex, patching files: tokens but no dollars.
        send(.codex, codexRun, .start, ago: 420) { $0.directory = "/srv/infra"; $0.model = "gpt-5.1-codex-mini"; $0.machine = "buildbox" }
        send(.codex, codexRun, .prompt, ago: 400) { $0.prompt = "Pin the base images in every Dockerfile" }
        send(.codex, codexRun, .tool, ago: 4) {
            $0.tool = .init(name: "apply_patch", id: "call_7", input: bash("*** Begin Patch\n*** Update File: docker/api.Dockerfile\n@@\n-FROM swift:6.2\n+FROM swift:6.2.1-noble\n*** End Patch"))
            $0.tokens = .init(input: 18_400, output: 2_100, cacheRead: 96_000)
        }

        // Codex asking first: a short window before its own prompt takes over.
        send(.codex, codexAsk, .start, ago: 90) { $0.directory = "/Users/sam/code/ml-pipeline"; $0.model = "gpt-5.1-codex-mini" }
        send(.codex, codexAsk, .prompt, ago: 80) { $0.prompt = "Clean the build cache" }
        send(.codex, codexAsk, .permission, ago: 0) {
            $0.permission = .init(action: "Bash", input: bash("rm -rf .build/cache"))
            $0.wait = true
            $0.timeout = 20
            $0.tokens = .init(input: 9_800, output: 640)
        }

        // Codex waiting in its terminal (asked while the board was away).
        send(.codex, codexTerminal, .start, ago: 700) { $0.directory = "/srv/docs"; $0.model = "gpt-5.1-codex"; $0.machine = "buildbox" }
        send(.codex, codexTerminal, .prompt, ago: 650) { $0.prompt = "Regenerate the API reference" }
        send(.codex, codexTerminal, .waiting, ago: 120) { $0.waitingFor = "approve in terminal"; $0.tokens = .init(input: 22_000, output: 3_300) }
        return (store, hub)
    }

    static func ref(_ kind: AgentKind, _ id: String) -> SessionRef { SessionRef(host: kind.rawValue, id: id) }

    static func overview() -> CockpitScreen { CockpitSamples.screen(store().0) }

    static func detail(_ kind: AgentKind, _ id: String) -> CockpitScreen {
        CockpitSamples.detail(ref(kind, id), store: store().0)
    }

    /// The board prompt for `id`'s pending request.
    static func prompt(_ kind: AgentKind, _ id: String) -> CockpitScreen {
        let store = store().0
        let screen = CockpitSamples.screen(store)
        if let item = store.state.attention.first(where: { $0.session == ref(kind, id) }) {
            screen.nav.push(screen.nav.pane(for: item))
        }
        return screen
    }

    static let entries: [Gallery.Entry] = [
        Gallery.Entry("cockpit-agents", "Cockpit with Claude Code and Codex sessions among OpenCode ones") { overview() },
        Gallery.Entry("cockpit-agents-claude", "Claude Code session detail: watch only, dollars from its transcript") { detail(.claude, claudeRun) },
        Gallery.Entry("cockpit-agents-codex", "Codex session detail: tokens, no dollars, on another machine") { detail(.codex, codexRun) },
        Gallery.Entry("cockpit-agents-terminal", "Codex waiting for an answer in its own terminal") { detail(.codex, codexTerminal) },
        Gallery.Entry("cockpit-agents-permission-claude", "Claude Code permission by touch, with an always rule") { prompt(.claude, claudeAsk) },
        Gallery.Entry("cockpit-agents-permission-codex", "Codex permission: allow or deny within its window, no always") { prompt(.codex, codexAsk) },
        Gallery.Entry("cockpit-agents-question", "Claude Code question by touch") { prompt(.claude, claudeQuestion) },
    ]
}
