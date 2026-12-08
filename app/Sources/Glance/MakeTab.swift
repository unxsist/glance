#if canImport(AppKit) && canImport(SwiftUI)
import AppKit
import GlanceCore
import GlanceRuntime
import SwiftUI

/// A page made earlier, as the list shows it.
struct MadePage: Equatable, Identifiable {
    var name: String
    var title: String
    var summary: String?
    var requests: [String]
    var agent: String?
    var updated: Date
    var file: URL
    var id: String { name }

    init(_ made: MakeStore.Made) {
        let j = made.json
        name = made.name
        title = j["title"]?.string ?? made.name
        summary = j["summary"]?.string
        requests = made.requests
        agent = j["agent"]?.string
        updated = made.updated
        file = made.file
    }
}

/// PNGs of a job's pages, decoded once per job version.
@MainActor
enum MakePictures {
    private static var cache: [String: NSImage] = [:]

    static func image(_ engine: GlanceEngine, job: MakeJobSnapshot, theme: String, draft: Bool) -> NSImage? {
        let key = "\(job.id)|\(theme)|\(draft)|\(draft ? job.drafts : job.version)"
        if let hit = cache[key] { return hit }
        guard let data = engine.maker.picture(job.id, theme: theme, draft: draft), let image = NSImage(data: data) else { return nil }
        if cache.count > 60 { cache.removeAll() }
        cache[key] = image
        return image
    }
}

struct MakeTab: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette
    @State private var prompt = ""
    @State private var refine: String?
    @State private var agent: MakeAgentKind?
    @State private var startError: String?

    var body: some View {
        let jobs = model.makeJobs.filter { $0.status != .discarded && $0.status != .installed }
        HStack(alignment: .top, spacing: 18) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(jobs) { job in
                        switch job.status {
                        case .ready: ReadyPanel(job: job)
                        case .working: WorkingPanel(job: job)
                        default: EndedPanel(job: job) { prompt = job.prompt; refine = job.refine }
                        }
                    }
                    DescribePanel(prompt: $prompt, refine: $refine, agent: $agent, error: $startError,
                                  busy: jobs.contains { $0.status == .working })
                }
                .padding(.leading, 22)
                .padding(.vertical, 12)
            }
            .scrollIndicators(.hidden)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    AgentsPanel()
                    MadePanel { name in
                        refine = name
                        prompt = ""
                    }
                }
                .padding(.trailing, 22)
                .padding(.vertical, 12)
            }
            .scrollIndicators(.hidden)
            .frame(width: 380)
        }
    }
}

// MARK: - Describing

private struct DescribePanel: View {
    @Binding var prompt: String
    @Binding var refine: String?
    @Binding var agent: MakeAgentKind?
    @Binding var error: String?
    let busy: Bool
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette

    var body: some View {
        let agents = model.engine.maker.agents
        let chosen = (try? model.engine.maker.chooseAgent(agent))
        let settings = model.engine.maker.settings
        HUDPanel(title: refine == nil ? "Describe a page" : "Change a page", tone: .accent2) {
            if let refine {
                HStack(spacing: 8) {
                    Chip(text: "Changing \(model.madePages.first { $0.name == refine }?.title ?? refine)", tone: .accent2)
                    Button("Make a new one instead") { self.refine = nil }.buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
                }
            }
            ZStack(alignment: .topLeading) {
                TextEditor(text: $prompt)
                    .font(HUDFont.label(15))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(minHeight: 84)
                    .background(palette.background.opacity(0.85))
                    .overlay(Rectangle().strokeBorder(palette.edge.opacity(0.7), lineWidth: 1))
                if prompt.isEmpty {
                    Text(refine == nil ? "my open pull requests and whether their checks pass" : "bigger text, and amber when it gets busy")
                        .font(HUDFont.label(15)).foregroundStyle(palette.dim.opacity(0.7))
                        .padding(.horizontal, 13).padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
            }
            HStack(spacing: 8) {
                Caption(text: "Agent")
                ForEach(agents, id: \.kind.rawValue) { info in
                    Button("\(info.kind.displayName)\(info.version.map { " \($0)" } ?? "")") { agent = info.kind }
                        .buttonStyle(HUDButtonStyle(tone: chosen == info.kind ? .accent2 : .dim, compact: true))
                        .disabled(!info.installed)
                        .help(info.installed ? info.path ?? "" : "\(info.kind.displayName) is not installed")
                }
                Spacer()
            }
            // What it costs, before anyone presses the button.
            HStack(alignment: .top, spacing: 10) {
                HUDIcon(name: "cost", tone: .warn, size: 22)
                VStack(alignment: .leading, spacing: 3) {
                    Text(costLine(chosen, settings)).font(HUDFont.label(13, bold: true)).foregroundStyle(palette.warn)
                    Text("Your own \(chosen?.displayName ?? "agent") account pays for it, as if you ran it yourself. At most \(settings.maxAttempts) attempts and \(Int(settings.minutes)) minutes; you can cancel at any time. Nothing it writes runs as a page until you approve the code.")
                        .font(HUDFont.label(11)).foregroundStyle(palette.dim)
                }
            }
            .padding(10)
            .background(PaintedFrame(name: "panel-alert", tone: .warn).opacity(0.9))
            HStack(spacing: 10) {
                Button(busy ? "Making a page…" : (refine == nil ? "Make it" : "Change it")) { start(chosen) }
                    .buttonStyle(HUDButtonStyle(tone: .accent2))
                    .disabled(busy || chosen == nil || prompt.trimmingCharacters(in: .whitespacesAndNewlines).count < 3)
                    .keyboardShortcut(.return, modifiers: .command)
                if let board = targetBoard {
                    Text("Progress shows on \(board.name).").font(HUDFont.label(11)).foregroundStyle(palette.dim)
                }
                Spacer()
            }
            if let error { Text(error).font(HUDFont.label(12)).foregroundStyle(palette.danger) }
        }
    }

    private var targetBoard: BoardSnapshot? { model.board(model.selectedBoard) ?? model.liveBoards.first }

    private func costLine(_ agent: MakeAgentKind?, _ s: MakeSettings) -> String {
        switch agent {
        case .claude?: return String(format: "COSTS MONEY: up to $%.2f a page (usually a few cents)", s.budgetUSD)
        case .codex?: return "USES YOUR CODEX ALLOWANCE: tokens, shown as it goes"
        case nil: return "NEEDS CLAUDE CODE OR CODEX, SIGNED IN ON THIS MAC"
        }
    }

    private func start(_ agent: MakeAgentKind?) {
        error = nil
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = MakeRequest(prompt: text, refine: refine, agent: agent, boards: targetBoard.map { [$0.id] } ?? [], origin: "studio")
        do {
            _ = try model.engine.maker.start(request)
            prompt = ""
            refine = nil
            model.refreshMake()
        } catch {
            self.error = "\(error)"
        }
    }
}

// MARK: - A page being made

private struct WorkingPanel: View {
    let job: MakeJobSnapshot
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette

    var body: some View {
        HUDPanel(title: "Being made", tone: .accent2, highlighted: true, trailing: "\(job.agent.displayName) · attempt \(job.attempt) of \(job.maxAttempts)") {
            Text("“\(job.prompt)”").font(HUDFont.label(15, bold: true)).lineLimit(3)
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(job.stageLabel.uppercased()).font(HUDFont.display(15, .heavy)).foregroundStyle(palette.accent2)
                    ProgressView(value: job.progress).tint(palette.accent2)
                    ForEach(job.steps, id: \.id) { step in
                        HStack(spacing: 8) {
                            StatusDot(tone: tone(step.state), size: 7)
                            Text(step.label.uppercased()).font(HUDFont.label(11, bold: true))
                                .foregroundStyle(step.state == .pending ? palette.dim : palette.text)
                            if let d = step.detail { Text(d).font(HUDFont.mono(10)).foregroundStyle(palette.dim).lineLimit(1) }
                        }
                    }
                    Text("\(elapsed) · \(spend)").font(HUDFont.mono(11)).foregroundStyle(palette.dim)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let draft = MakePictures.image(model.engine, job: job, theme: model.palette.name.lowercased(), draft: true) {
                    VStack(spacing: 4) {
                        BezelFrame { Image(nsImage: draft).resizable().interpolation(.medium) }.frame(width: 250)
                        Caption(text: "Latest draft")
                    }
                }
            }
            CodeBlock(text: job.activity.suffix(6).map(\.text).joined(separator: "\n"))
            HStack {
                Button("Cancel") { try? model.engine.maker.cancel(job.id) }.buttonStyle(HUDButtonStyle(tone: .danger, compact: true))
                Text("Stops the agent; nothing is installed.").font(HUDFont.label(11)).foregroundStyle(palette.dim)
            }
        }
    }

    private var elapsed: String { "\(Int(job.elapsed) / 60):" + String(format: "%02d", Int(job.elapsed) % 60) }
    private var spend: String { job.costUSD.map { String(format: "$%.3f so far", $0) } ?? (job.inputTokens > 0 ? "\(job.inputTokens / 1000)K tokens" : "no spend reported yet") }

    private func tone(_ s: MakeStep.State) -> HUD.Tone {
        switch s {
        case .done: return .ok
        case .active: return .accent2
        case .failed: return .danger
        case .pending: return .dim
        }
    }
}

// MARK: - Ready: look, read, approve

private struct ReadyPanel: View {
    let job: MakeJobSnapshot
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette
    @State private var showSource = true
    @State private var readIt = false
    @State private var error: String?

    var body: some View {
        let trust = job.trust
        HUDPanel(title: "Ready: look before you install", tone: .warn, highlighted: true, trailing: job.name.map { "widget:\($0)" }) {
            HStack(alignment: .firstTextBaseline) {
                Text(job.title ?? "New page").font(HUDFont.display(18, .heavy)).foregroundStyle(palette.text)
                Spacer()
                Text(facts).font(HUDFont.mono(11)).foregroundStyle(palette.dim)
            }
            Text("“\(job.prompt)”" + (job.summary.map { " · \($0)" } ?? "")).font(HUDFont.label(12)).foregroundStyle(palette.dim).lineLimit(2)
            HStack(spacing: 12) {
                ForEach(["neon", "amber", "matrix"], id: \.self) { theme in
                    VStack(spacing: 4) {
                        BezelFrame {
                            if let image = MakePictures.image(model.engine, job: job, theme: theme, draft: false) {
                                Image(nsImage: image).resizable().interpolation(.none)
                            } else {
                                SwiftUI.Color.black
                            }
                        }
                        Caption(text: theme)
                    }
                }
            }
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Caption(text: "What the code does")
                    ForEach(trust?.summaryLines ?? [], id: \.self) { line in
                        let careful = line.hasPrefix("CAREFUL")
                        HStack(spacing: 6) {
                            HUDIcon(name: careful ? "needs-you" : "done", tone: careful ? .danger : .ok, size: 14)
                            Text(line).font(HUDFont.label(12, bold: careful)).foregroundStyle(careful ? palette.danger : palette.text)
                        }
                    }
                    if !job.warnings.isEmpty {
                        Text("Check warnings: " + job.warnings.prefix(2).joined(separator: "; ")).font(HUDFont.label(11)).foregroundStyle(palette.warn)
                    }
                }
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 8) {
                    if trust?.needsCare == true {
                        Toggle(isOn: $readIt) {
                            Text("I have read the code and accept what it does").font(HUDFont.label(12, bold: true)).foregroundStyle(palette.danger)
                        }
                        .toggleStyle(.checkbox)
                    }
                    HStack(spacing: 10) {
                        Button("Install") { install() }
                            .buttonStyle(HUDButtonStyle(tone: .ok))
                            .disabled(trust == nil || (trust?.needsCare == true && !readIt))
                        Button("Discard") { try? model.engine.maker.discard(job.id); model.refreshMake() }
                            .buttonStyle(HUDButtonStyle(tone: .danger))
                    }
                    Text("Installing is the approval: this exact code then runs as you, \(trust?.schedule.lowercased() ?? "as a page"), on every board that shows it.")
                        .font(HUDFont.label(11)).foregroundStyle(palette.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(width: 300)
            }
            HStack {
                Button(showSource ? "Hide the code" : "Read the code (\(trust?.lines ?? 0) lines)") { showSource.toggle() }
                    .buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
                if let sha = trust?.sha256 { Text("sha256 \(sha.prefix(16))…").font(HUDFont.mono(10)).foregroundStyle(palette.dim) }
                Spacer()
            }
            if showSource, let source = model.engine.maker.source(job.id) {
                ScrollView {
                    CodeBlock(text: source.text)
                }
                .frame(maxHeight: 260)
            }
            if let error { Text(error).font(HUDFont.label(12)).foregroundStyle(palette.danger) }
        }
    }

    private var facts: String {
        var parts = [job.agent.displayName, "\(Int(job.elapsed)) s"]
        if let c = job.costUSD { parts.append(String(format: "$%.3f", c)) }
        else if job.inputTokens > 0 { parts.append("\(job.inputTokens / 1000)K tokens") }
        if job.attempt > 1 { parts.append("\(job.attempt) attempts") }
        return parts.joined(separator: " · ")
    }

    private func install() {
        guard let sha = job.trust?.sha256 else { return }
        do {
            let name = try model.engine.maker.approve(job.id, by: "studio", sha256: sha, acceptRisks: readIt)
            model.refreshMake()
            error = nil
            if let board = model.board(model.selectedBoard) ?? model.liveBoards.first {
                model.engine.showPage(board.id, page: WidgetHost.pageID(name))
            }
        } catch {
            self.error = "\(error)"
        }
    }
}

private struct EndedPanel: View {
    let job: MakeJobSnapshot
    let retry: () -> Void
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette

    var body: some View {
        let tone: HUD.Tone = job.status == .cancelled ? .dim : .danger
        HUDPanel(title: job.stageLabel, tone: tone, highlighted: job.status != .cancelled) {
            Text("“\(job.prompt)”").font(HUDFont.label(13, bold: true))
            if let message = job.message { Text(message).font(HUDFont.label(12)).foregroundStyle(palette.text.opacity(0.85)) }
            HStack {
                Button("Try again") { retry() }.buttonStyle(HUDButtonStyle(compact: true))
                Button("Dismiss") { try? model.engine.maker.discard(job.id); model.refreshMake() }.buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
            }
        }
    }
}

// MARK: - Side

private struct AgentsPanel: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette

    var body: some View {
        let maker = model.engine.maker
        let s = maker.settings
        HUDPanel(title: "Who writes it") {
            ForEach(maker.agents, id: \.kind.rawValue) { info in
                HStack(spacing: 8) {
                    StatusDot(tone: info.installed ? .ok : .dim, size: 7)
                    Text(info.kind.displayName).font(HUDFont.label(13, bold: true))
                    Spacer()
                    Text(info.installed ? (info.version ?? "installed") : "not installed").font(HUDFont.mono(11)).foregroundStyle(palette.dim)
                }
            }
            Fact(key: "Limits", value: String(format: "$%.2f, %d attempts, %d min a page", s.budgetUSD, s.maxAttempts, Int(s.minutes)))
            Fact(key: "Sandbox", value: WidgetSandbox.detected.summary)
            Text("The agent runs headless in a job folder with your own sign-in; the drafts it previews and Glance's check run in that sandbox. Limits are in make.json next to the config.")
                .font(HUDFont.label(11)).foregroundStyle(palette.dim)
        }
    }
}

private struct MadePanel: View {
    let change: (String) -> Void
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette

    var body: some View {
        HUDPanel(title: "Made pages", trailing: "\(model.madePages.count)") {
            if model.madePages.isEmpty {
                Text("Pages you make and install appear here, with every request that shaped them.").font(HUDFont.label(12)).foregroundStyle(palette.dim)
            }
            ForEach(model.madePages) { page in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        HUDIcon(name: "sparkle", tone: .accent2, size: 18)
                        Text(page.title).font(HUDFont.label(13, bold: true))
                        Text("widget:\(page.name)").font(HUDFont.mono(10)).foregroundStyle(palette.dim)
                        Spacer()
                    }
                    ForEach(page.requests.suffix(2), id: \.self) { r in
                        Text("“\(r)”").font(HUDFont.label(11)).foregroundStyle(palette.dim).lineLimit(1)
                    }
                    HStack(spacing: 8) {
                        Button("Change") { change(page.name) }.buttonStyle(HUDButtonStyle(tone: .accent2, compact: true))
                        Button("Show") {
                            if let b = model.board(model.selectedBoard) ?? model.liveBoards.first {
                                if !b.pages.contains(where: { $0.id == WidgetHost.pageID(page.name) }) { model.addPage(b, WidgetHost.pageID(page.name)) }
                                model.engine.showPage(b.id, page: WidgetHost.pageID(page.name))
                            }
                        }
                        .buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
                        Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([page.file]) }.buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
                    }
                }
                .padding(10)
                .background(PaintedFrame(name: "row", tone: .dim).opacity(0.6))
            }
        }
    }
}
#endif
