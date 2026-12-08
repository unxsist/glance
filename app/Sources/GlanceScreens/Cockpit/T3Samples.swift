import Foundation
import GlanceCockpit
import GlanceCore

/// Gallery samples with T3 Code threads: this computer's and two linked
/// machines', Claude Code and Codex behind them, in every state the board
/// tells apart. They go through the real `T3Reducer`, so what shows is what
/// the T3 source would produce from the same threads.
enum T3Samples {
    /// Keeps the sample hubs alive (their hosts' backends hold them weakly).
    private final class Keep: @unchecked Sendable {
        let lock = NSLock()
        var hubs: [AgentHub] = []
    }
    private static let keep = Keep()

    static let running = "3f1c7a20-t3-running"
    static let approval = "7be0d511-t3-approval"
    static let question = "a02c44e9-t3-question"
    static let finished = "c9d2e0b7-t3-finished"
    static let failed = "e51a9f03-t3-failed"
    static let hooked = "5d80b6c4-t3-hooked"

    static func store() -> CockpitStore {
        let now = SampleCockpit.epoch
        let store = CockpitStore(clock: { now })
        store.update { $0.now = now }
        func ago(_ seconds: Double) -> Date { now.addingTimeInterval(-seconds) }
        let drivers = ["claudeAgent": "claudeAgent", "codex": "codex"]

        // This computer's own T3 server: no machine name on its rows.
        var studio = T3MachineSnapshot(environmentID: "env-studio", label: "studio", drivers: drivers)
        studio.projects = ["p-site": T3Project(id: "p-site", title: "site", workspaceRoot: "/Users/sam/code/site")]
        studio.threads = [
            T3Thread(id: question, projectID: "p-site", title: "Pricing page copy", status: "waiting", providerInstanceID: "claudeAgent",
                     model: "claude-sonnet-5", createdAt: ago(900), updatedAt: ago(50)),
            T3Thread(id: hooked, projectID: "p-site", title: "Tidy the footer links", status: "running", providerInstanceID: "claudeAgent",
                     model: "claude-haiku-5", createdAt: ago(240), updatedAt: ago(3)),
        ]
        studio.details[question] = T3ThreadDetail(
            pendingRequests: 1, runStartedAt: ago(400),
            items: [
                T3Item(type: "user_message", status: "completed", text: "Rewrite the pricing page copy", id: "i1", updatedAt: ago(400)),
                T3Item(type: "assistant_message", status: "completed", text: "Two tiers read cleanly. Before I write the copy I need to know how the yearly price is shown.", id: "i2", updatedAt: ago(60)),
                T3Item(type: "user_input_request", status: "waiting", title: "Yearly price", id: "i3", updatedAt: ago(50)),
            ],
            questions: [T3Question(requestID: "r1", header: "Yearly price", question: "Show the yearly price per month or per year?", options: ["Per month", "Per year"])])
        studio.details[hooked] = T3ThreadDetail(runStartedAt: ago(240))

        // A linked machine with an approval waiting and a finished thread.
        var devbox = T3MachineSnapshot(environmentID: "env-devbox", label: "devbox", isLinked: true, drivers: drivers)
        devbox.projects = [
            "p-api": T3Project(id: "p-api", title: "billing-api", workspaceRoot: "/home/sam/code/billing-api"),
            "p-infra": T3Project(id: "p-infra", title: "infra", workspaceRoot: "/srv/infra"),
        ]
        devbox.threads = [
            T3Thread(id: running, projectID: "p-api", title: "Webhook retries on the job queue", status: "running", providerInstanceID: "claudeAgent",
                     model: "claude-sonnet-5", createdAt: ago(1300), updatedAt: ago(2)),
            T3Thread(id: approval, projectID: "p-infra", title: "Pin the base images", status: "waiting", providerInstanceID: "codex",
                     model: "gpt-5.1-codex", createdAt: ago(700), updatedAt: ago(35)),
            T3Thread(id: finished, projectID: "p-api", title: "Explain the invoice rounding", status: "completed", providerInstanceID: "codex",
                     model: "gpt-5.1-codex-mini", createdAt: ago(1500), updatedAt: ago(310)),
        ]
        devbox.details[running] = T3ThreadDetail(
            worktreePath: "/home/sam/code/billing-api", runStartedAt: ago(610),
            items: [
                T3Item(type: "user_message", status: "completed", text: "Move the webhook retries onto the job queue", id: "i1", updatedAt: ago(610)),
                T3Item(type: "assistant_message", status: "completed", text: "The retries now go through RetryJob. Running the tests for the three delivery paths.", id: "i2", updatedAt: ago(20)),
                T3Item(type: "file_change", status: "completed", title: "Sources/Webhooks/RetryJob.swift", id: "i3", updatedAt: ago(14)),
                T3Item(type: "command_execution", status: "running", title: "swift test --filter WebhookRetryTests", id: "i4", updatedAt: ago(9)),
            ])
        devbox.details[approval] = T3ThreadDetail(
            pendingRequests: 1, runStartedAt: ago(420),
            items: [
                T3Item(type: "user_message", status: "completed", text: "Pin the base images in every Dockerfile", id: "i1", updatedAt: ago(420)),
                T3Item(type: "assistant_message", status: "completed", text: "All four Dockerfiles are pinned. Pushing the branch so CI can build them.", id: "i2", updatedAt: ago(40)),
                T3Item(type: "approval_request", status: "waiting", title: "git push origin pin-base-images", id: "i3", updatedAt: ago(35)),
            ])
        devbox.details[finished] = T3ThreadDetail(
            runStartedAt: ago(380), runEndedAt: ago(310),
            items: [
                T3Item(type: "user_message", status: "completed", text: "Why do invoice totals differ by a cent?", id: "i1", updatedAt: ago(380)),
                T3Item(type: "assistant_message", status: "completed", text: "Each line is rounded before the sum. Rounding the total once removes the difference.", id: "i2", updatedAt: ago(310)),
            ])

        // Another linked machine, with a thread that failed.
        var tower = T3MachineSnapshot(environmentID: "env-tower", label: "tower", isLinked: true, drivers: drivers)
        tower.projects = ["p-game": T3Project(id: "p-game", title: "orbit", workspaceRoot: "C:\\code\\orbit")]
        tower.threads = [
            T3Thread(id: failed, projectID: "p-game", title: "Bake the lightmaps", status: "failed", providerInstanceID: "claudeAgent",
                     model: "claude-opus-5.5", createdAt: ago(2000), updatedAt: ago(140)),
        ]
        tower.details[failed] = T3ThreadDetail(
            runStartedAt: ago(500), runEndedAt: ago(140),
            items: [
                T3Item(type: "user_message", status: "completed", text: "Bake the lightmaps for the hangar level", id: "i1", updatedAt: ago(500)),
                T3Item(type: "error", status: "failed", text: "The provider stopped answering", id: "i2", updatedAt: ago(140)),
            ])

        // One thread also reports through Claude Code's own hooks: it shows
        // once, as the hook session, marked as running in T3 Code.
        var options = AgentHub.Options()
        options.sweepInterval = 1e6  // frozen in time: nothing ages out
        let hub = AgentHub(store: store, options: options, clock: { now })
        hub.audience = { true }
        hub.localMachine = "studio"
        keep.lock.lock(); keep.hubs.append(hub); keep.lock.unlock()
        func send(_ event: AgentReport.Event, ago seconds: Double, _ fill: (inout AgentReport) -> Void = { _ in }) {
            var r = AgentReport(agent: .claude, session: "4c2e9a17-claude-in-t3", event: event)
            r.at = now.timeIntervalSince1970 - seconds
            r.t3Thread = hooked
            fill(&r)
            hub.report(r)
        }
        send(.start, ago: 240) { $0.directory = "/Users/sam/code/site"; $0.model = "claude-haiku-5" }
        send(.prompt, ago: 235) { $0.prompt = "Tidy the footer links" }
        send(.tool, ago: 3) {
            $0.tool = .init(name: "Edit", id: "toolu_09", input: .object(["file_path": .string("/Users/sam/code/site/src/Footer.tsx")]))
            $0.cost = 0.07
            $0.tokens = .init(input: 9_400, output: 1_100, cacheRead: 88_000, cumulative: true)
        }

        store.update { T3Reducer.apply([studio, devbox, tower], now: now, to: &$0) }
        return store
    }

    static func ref(_ id: String) -> SessionRef { SessionRef(host: T3Reducer.localHost, id: id) }

    static let entries: [Gallery.Entry] = [
        Gallery.Entry("cockpit-t3", "Cockpit with T3 Code threads from this computer and two linked machines") { CockpitSamples.screen(store()) },
        Gallery.Entry("cockpit-t3-running", "T3 Code thread on a linked machine: Claude Code running a command, watch only") {
            CockpitSamples.detail(ref(running), store: store())
        },
        Gallery.Entry("cockpit-t3-approval", "T3 Code thread waiting for an approval, which is given in T3 Code") {
            CockpitSamples.detail(ref(approval), store: store())
        },
        Gallery.Entry("cockpit-t3-question", "T3 Code thread waiting for an answer, which is given in T3 Code") {
            CockpitSamples.detail(ref(question), store: store())
        },
        Gallery.Entry("cockpit-t3-failed", "T3 Code thread that failed, on a Windows machine") { CockpitSamples.detail(ref(failed), store: store()) },
        Gallery.Entry("cockpit-t3-hooks", "A T3 Code thread that Claude Code's hooks also report: one session, marked as in T3") {
            CockpitSamples.detail(SessionRef(host: AgentKind.claude.rawValue, id: "4c2e9a17-claude-in-t3"), store: store())
        },
    ]
}
