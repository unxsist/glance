import Foundation
import GlanceControl
import GlanceCore

/// One job as a value, for UIs in the same process (the Mac app): the same
/// facts `GET /v1/make/jobs/{id}` gives, without going through JSON.
public struct MakeJobSnapshot: Equatable, Sendable, Identifiable {
    public var id: String
    /// Bumps on every change.
    public var version: Int
    public var prompt: String
    /// The made page being changed, for a change request.
    public var refine: String?
    public var agent: MakeAgentKind
    public var model: String?
    public var status: MakeStatus
    public var stage: MakeStage
    public var stageLabel: String
    /// 0...1, from what the agent really did.
    public var progress: Double
    public var attempt: Int
    public var maxAttempts: Int
    public var started: Date
    public var elapsed: TimeInterval
    /// Dollars (Claude Code); nil when the agent reports only tokens.
    public var costUSD: Double?
    public var inputTokens: Int
    public var outputTokens: Int
    /// Why it ended, or what to do now.
    public var message: String?
    public var steps: [MakeStep]
    /// The newest lines of the activity log, oldest first.
    public var activity: [MakeActivity]
    public var drafts: Int
    /// What the agent says the page shows (from its manifest).
    public var title: String?
    public var summary: String?
    /// What the code does; set once the page is ready.
    public var trust: MakeTrustSummary?
    /// Warnings from Glance's own check.
    public var warnings: [String]
    /// The widget name it is (or will be) installed under.
    public var name: String?
    public var installed: String?
}

extension MakeJob {
    /// The job as a value. `activity` keeps the last `lines` entries.
    public func snapshot(lines: Int = 40) -> MakeJobSnapshot {
        read { j in
            MakeJobSnapshot(
                id: j.id, version: j.version, prompt: j.request.prompt, refine: j.request.refine, agent: j.agent, model: j.model,
                status: j.status, stage: j.stage, stageLabel: j.stageLabel, progress: j.progress,
                attempt: j.attempt, maxAttempts: j.maxAttempts, started: j.started,
                elapsed: (j.finished ?? Date()).timeIntervalSince(j.started),
                costUSD: j.costUSD, inputTokens: j.inputTokens, outputTokens: j.outputTokens, message: j.message,
                steps: j.steps, activity: Array(j.activity.suffix(lines)), drafts: j.drafts,
                title: j.manifest?["title"]?.string, summary: j.manifest?["summary"]?.string ?? j.summary,
                trust: j.trust, warnings: j.report?.warnings.map(\.message) ?? [],
                name: j.installedName ?? j.plannedName, installed: j.installedName)
        }
    }
}

extension PageMaker {
    /// Every job, newest first, as values.
    public func snapshots(lines: Int = 40) -> [MakeJobSnapshot] {
        jobs.map { $0.snapshot(lines: lines) }.sorted { $0.started > $1.started }
    }

    /// `approve`, bound to what the user was shown: refused (409) when the
    /// source changed since the UI read `sha256` from the trust summary.
    @discardableResult
    public func approve(_ id: String, by who: String, sha256 shown: String, acceptRisks: Bool = false) throws -> String {
        guard let job = job(id) else { throw MakeError(404, "No job \(id).") }
        guard let trust = job.read({ $0.trust }), trust.sha256 == shown else {
            throw MakeError(409, "The page changed since it was shown. Look at it again before installing.")
        }
        return try approve(id, by: who, acceptRisks: acceptRisks)
    }
}

/// An agent that "writes" a fixed widget, step by step, at a human pace:
/// for demos and screenshots (the Mac app's `--demo`), so the whole path
/// after the agent (Glance's own check, the pictures, the trust summary,
/// approval) is the real one without spending anyone's account.
public final class ScriptedMakeDriver: MakeAgentDriver, @unchecked Sendable {
    public struct Script: Sendable {
        /// Picked when the request contains this text (any case); the first script otherwise.
        public var keyword: String
        public var fileName: String
        public var source: String
        public var manifest: String
        public init(keyword: String = "", fileName: String, source: String, manifest: String) {
            self.keyword = keyword
            self.fileName = fileName
            self.source = source
            self.manifest = manifest
        }
    }

    public let scripts: [Script]
    /// Seconds between the steps the agent "takes".
    public var pace: Double
    public var costUSD: Double

    public init(scripts: [Script], pace: Double = 0.4, costUSD: Double = 0.018) {
        self.scripts = scripts
        self.pace = pace
        self.costUSD = costUSD
    }

    public convenience init(fileName: String, source: String, manifest: String, pace: Double = 0.4, costUSD: Double = 0.018) {
        self.init(scripts: [Script(fileName: fileName, source: source, manifest: manifest)], pace: pace, costUSD: costUSD)
    }

    public func run(_ request: MakeAgentRequest, kind: MakeAgentKind, events: @escaping (MakeAgentEvent) -> Void,
                    shouldStop: @escaping () -> Bool) -> MakeAgentOutcome {
        var outcome = MakeAgentOutcome()
        outcome.session = "demo-session"
        func step(_ event: MakeAgentEvent) -> Bool {
            events(event)
            let end = Date().addingTimeInterval(pace)
            while Date() < end {
                if shouldStop() { return false }
                Thread.sleep(forTimeInterval: min(0.05, pace))
            }
            return true
        }
        let dir = request.directory
        let prompt = request.prompt.lowercased()
        guard let script = scripts.first(where: { !$0.keyword.isEmpty && prompt.contains($0.keyword.lowercased()) }) ?? scripts.first else {
            outcome.isError = true
            outcome.error = "no script"
            return outcome
        }
        let fileName = script.fileName
        guard step(.session("demo-session")),
              step(.read(dir.appendingPathComponent("BRIEF.md").path)),
              step(.ran("./try uptime")) else { return outcome }
        try? Data(script.source.utf8).write(to: dir.appendingPathComponent(fileName))
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.appendingPathComponent(fileName).path)
        guard step(.wrote(dir.appendingPathComponent(fileName).path)) else { return outcome }
        try? Data(script.manifest.utf8).write(to: dir.appendingPathComponent("manifest.json"))
        guard step(.wrote(dir.appendingPathComponent("manifest.json").path)) else { return outcome }
        outcome.costUSD = costUSD
        outcome.summary = "Wrote \(fileName) and checked it with ./preview."
        return outcome
    }
}
