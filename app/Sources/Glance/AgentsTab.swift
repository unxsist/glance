#if canImport(AppKit) && canImport(SwiftUI)
import AppKit
import GlanceCockpit
import GlanceCore
import GlanceRuntime
import SwiftUI

struct AgentsTab: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    SummaryStrip()
                    let waiting = model.cockpit.attention
                    if !waiting.isEmpty {
                        HUDPanel(title: "Needs you", tone: .warn, highlighted: true, trailing: "\(waiting.count) waiting") {
                            ForEach(waiting) { item in
                                AttentionRow(item: item)
                                if item.id != waiting.last?.id { Divider().overlay(palette.edge) }
                            }
                        }
                    }
                    SessionsPanel()
                }
                .padding(.leading, 22)
                .padding(.vertical, 12)
            }
            .scrollIndicators(.hidden)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HooksPanel()
                    HostsPanel()
                    PairPanel()
                }
                .padding(.trailing, 22)
                .padding(.vertical, 12)
            }
            .scrollIndicators(.hidden)
            .frame(width: 360)
        }
    }
}

private struct SummaryStrip: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette

    var body: some View {
        let s = model.summary
        let need = s.attention + s.agentQuestions
        HStack(spacing: 0) {
            Stat(value: "\(s.running)", label: "Running", tone: .accent, size: 30).frame(maxWidth: .infinity, alignment: .leading)
            Stat(value: "\(need)", label: "Need you", tone: need > 0 ? .warn : .dim, size: 30).frame(maxWidth: .infinity, alignment: .leading)
            Stat(value: "\(s.sessions)", label: "Sessions", tone: .accent2, size: 30).frame(maxWidth: .infinity, alignment: .leading)
            Stat(value: Format.cost(s.costPerHour), label: "Burn / hour", tone: .ok, size: 30).frame(maxWidth: .infinity, alignment: .leading)
            Stat(value: "\(s.hosts.filter(\.isLive).count)/\(s.hosts.count)", label: "Hosts live", tone: .accent, size: 30)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        .background(PaintedFrame(name: "panel", tone: .accent))
    }
}

private struct AttentionRow: View {
    let item: AttentionItem
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        let session = model.cockpit.session(item.session)
        HStack(alignment: .top, spacing: 12) {
            Portrait(id: item.session.id, size: 44)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(session?.displayTitle ?? item.session.id).font(HUDFont.label(14, bold: true)).lineLimit(1)
                    Spacer()
                    Text(waited).font(HUDFont.mono(11)).foregroundStyle(palette.warn)
                }
                HStack(spacing: 6) {
                    if let kind = session?.kind { Chip(text: kind.tag, tone: .accent2) }
                    Text("\(session?.projectName ?? "?") @ \(hostName(item.session.host))").font(HUDFont.label(11)).foregroundStyle(palette.dim)
                }
                switch item {
                case .permission(let p):
                    HStack(spacing: 6) {
                        Chip(text: p.title, tone: .warn)
                        Text(p.action).font(HUDFont.mono(11)).foregroundStyle(palette.dim)
                    }
                    // As on the board: what is approved must be what is seen, so a
                    // request with hidden characters can only be denied here.
                    let shown = Self.visible(p.detail)
                    let whole = shown == p.detail && p.savePatterns.allSatisfy { Self.visible($0) == $0 }
                    CodeBlock(text: shown)
                    if !whole {
                        Text("This request hides characters (shown as ?). Deny it here, or allow it in the terminal where it is shown whole.")
                            .font(HUDFont.label(11)).foregroundStyle(palette.warn)
                    }
                    HStack(spacing: 8) {
                        Button("Allow") { reply(p, .once) }.buttonStyle(HUDButtonStyle(tone: .ok, compact: true))
                            .disabled(!whole)
                        Button("Always") { reply(p, .always) }.buttonStyle(HUDButtonStyle(tone: .accent, compact: true))
                            .disabled(!whole)
                            .help(p.savePatterns.isEmpty ? "Allow and remember" : "Allow and remember: \(p.savePatterns.joined(separator: ", "))")
                        Button("Deny") { reply(p, .reject) }.buttonStyle(HUDButtonStyle(tone: .danger, compact: true))
                        if busy { ProgressView().controlSize(.small) }
                    }
                    .disabled(busy)
                case .question(let q):
                    Chip(text: q.isQuestion ? "Question" : "Form", tone: .warn)
                    Text(q.headline).font(HUDFont.label(13))
                    let options = q.fields.first?.options ?? []
                    if !options.isEmpty {
                        Text(options.map(\.label).joined(separator: " · ")).font(HUDFont.label(11)).foregroundStyle(palette.dim)
                    }
                    HStack(spacing: 8) {
                        if (session?.kind ?? .openCode) == .openCode {
                            Button("Open in OpenCode") {
                                if let url = URL(string: "opencode://session/\(q.session.id)") { NSWorkspace.shared.open(url) }
                            }
                            .buttonStyle(HUDButtonStyle(compact: true))
                        }
                        Text(session?.kind == .openCode || session == nil ? "or answer it on a board" : "answer it on a board or in \(session!.kind.displayName)")
                            .font(HUDFont.label(11)).foregroundStyle(palette.dim)
                    }
                }
                if let error { Text(error).font(HUDFont.label(11)).foregroundStyle(palette.danger) }
            }
        }
        .padding(.vertical, 4)
    }

    private var waited: String {
        let s = Int(model.cockpit.now.timeIntervalSince(item.askedAt))
        return s < 60 ? "\(max(0, s))s" : "\(s / 60)m \(s % 60)s"
    }

    private func hostName(_ id: String) -> String { model.cockpit.host(id)?.name ?? id }

    /// Control, format (zero-width, bidi) and separator characters other than
    /// the newline as `?`, the same rule the board's permission pane uses.
    static func visible(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control where scalar != "\n", .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate:
                out.append("?")
            default:
                out.append(scalar)
            }
        }
        return String(out)
    }

    private func reply(_ p: PendingPermission, _ decision: PermissionDecision) {
        busy = true
        error = nil
        let store = model.engine.cockpit
        Task {
            do { try await store.reply(to: p, decision) } catch { self.error = "\(error)" }
            busy = false
        }
    }
}

private struct SessionsPanel: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette

    var body: some View {
        let sessions = Array(model.cockpit.rootSessions.prefix(40))
        HUDPanel(title: "Sessions", trailing: "\(model.cockpit.sessions.count) total") {
            if sessions.isEmpty {
                Text(model.summary.hosts.contains(where: \.isLive)
                     ? "No sessions yet. Start one in OpenCode, Claude Code or Codex and it shows up here and on the boards."
                     : "No agents yet. OpenCode is found through its background service; Claude Code, Codex and OpenCode in a plain terminal report once their hooks are in (on the right); other machines are paired on the right.")
                    .font(HUDFont.label(12)).foregroundStyle(palette.dim)
            }
            ForEach(sessions) { s in
                SessionRow(session: model.cockpit.rollup(s), children: model.cockpit.children(of: s.ref).count, now: model.cockpit.now,
                           host: model.cockpit.host(s.host)?.name ?? s.host)
            }
        }
    }
}

private struct SessionRow: View {
    let session: CockpitSession
    let children: Int
    let now: Date
    let host: String
    @Environment(\.palette) private var palette

    var body: some View {
        let tone = tone(session.status)
        HStack(alignment: .center, spacing: 12) {
            Portrait(id: session.ref.id, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(session.displayTitle).font(HUDFont.label(14, bold: true)).lineLimit(1)
                    if children > 0 { Text("+\(children) sub").font(HUDFont.label(10)).foregroundStyle(palette.dim) }
                }
                HStack(spacing: 6) {
                    Chip(text: session.status.label, tone: tone)
                    Chip(text: session.kind.tag, tone: .accent2)
                    Text("\(session.projectName) @ \(host)").font(HUDFont.label(11)).foregroundStyle(palette.dim).lineLimit(1)
                }
                Text(session.activityLine).font(HUDFont.mono(11)).foregroundStyle(palette.tone(tone).opacity(0.9)).lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 3) {
                Text(Format.cost(session.cost)).font(HUDFont.display(14, .heavy)).foregroundStyle(palette.text).monospacedDigit()
                Text(clock).font(HUDFont.mono(11)).foregroundStyle(palette.dim)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(PaintedFrame(name: "row", tone: tone == .dim ? .dim : tone).opacity(session.status == .needsYou || session.status.isActive ? 1 : 0.55))
    }

    private var clock: String {
        if let run = session.runDuration(at: now) { return duration(run) }
        return duration(max(0, now.timeIntervalSince(session.updatedAt))) + " ago"
    }

    private func duration(_ t: TimeInterval) -> String {
        let s = Int(t)
        if s < 60 { return "\(s)s" }
        if s < 3600 { return String(format: "%d:%02d", s / 60, s % 60) }
        return "\(s / 3600)h \((s % 3600) / 60)m"
    }

    private func tone(_ s: SessionStatus) -> HUD.Tone {
        switch s {
        case .needsYou: return .warn
        case .running: return .accent
        case .retrying: return .warn
        case .failed: return .danger
        case .done: return .ok
        case .idle: return .dim
        }
    }
}

private struct HostsPanel: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette

    var body: some View {
        HUDPanel(title: "Hosts", trailing: "\(model.cockpit.hosts.count)") {
            if model.cockpit.hosts.isEmpty {
                Text("No hosts.").font(HUDFont.label(12)).foregroundStyle(palette.dim)
            }
            ForEach(model.cockpit.hosts) { host in
                HStack(alignment: .top, spacing: 10) {
                    StatusDot(tone: host.connection.isLive ? .ok : (host.connection == .connecting ? .warn : .danger)).padding(.top, 5)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(host.name).font(HUDFont.label(13, bold: true))
                            if host.isLocal { Chip(text: "this Mac", tone: .dim) }
                            Spacer()
                            Chip(text: host.connection.label, tone: host.connection.isLive ? .ok : .warn)
                        }
                        if let url = host.url { Text(url).font(HUDFont.mono(11)).foregroundStyle(palette.dim) }
                        if let version = host.serverVersion { Text("OpenCode \(version)").font(HUDFont.label(11)).foregroundStyle(palette.dim) }
                        if let detail = host.connection.detail { Text(detail).font(HUDFont.label(11)).foregroundStyle(palette.warn) }
                        if host.isLocal, host.connection != .live, host.url == nil {
                            Text("No local OpenCode server registered. Start OpenCode 2 (its background service writes ~/.local/state/opencode/service.json).")
                                .font(HUDFont.label(11)).foregroundStyle(palette.dim)
                        }
                    }
                }
            }
        }
    }
}

private struct PairPanel: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette
    @State private var url = "http://"
    @State private var code = ""
    @State private var name = ""
    @State private var busy = false
    @State private var result: (ok: Bool, text: String)?

    var body: some View {
        HUDPanel(title: "Pair another machine") {
            VStack(alignment: .leading, spacing: 6) {
                step(1, "On the other machine, let its OpenCode server listen on the network:")
                CodeBlock(text: "opencode service set hostname 0.0.0.0")
                step(2, "There, get a pairing code (valid five minutes, used once):")
                CodeBlock(text: "glance-watch pair-code")
                step(3, "Here: its address (port 49374 unless changed) and the code.")
            }
            field("Address", "http://studio.local:49374", $url)
            field("Code", "pairing code", $code)
            field("Name", "optional, e.g. Studio", $name)
            HStack {
                Button(busy ? "Pairing…" : "Pair") { pair() }
                    .buttonStyle(HUDButtonStyle(tone: .accent))
                    .disabled(busy || code.isEmpty || url.count < 10)
                Spacer()
            }
            if let result {
                Text(result.text).font(HUDFont.label(12)).foregroundStyle(result.ok ? palette.ok : palette.danger)
                if result.ok {
                    Button("Restart Glance now") { Relaunch.now() }.buttonStyle(HUDButtonStyle(tone: .ok, compact: true))
                }
            }
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(n)").font(HUDFont.display(12, .heavy)).foregroundStyle(palette.accent)
            Text(text).font(HUDFont.label(12)).foregroundStyle(palette.text.opacity(0.85))
        }
    }

    private func field(_ label: String, _ prompt: String, _ text: Binding<String>) -> some View {
        HStack {
            Caption(text: label).frame(width: 64, alignment: .leading)
            TextField(prompt, text: text).textFieldStyle(.roundedBorder).font(HUDFont.mono(12))
        }
    }

    private func pair() {
        busy = true
        result = nil
        let url = url.trimmingCharacters(in: .whitespaces), code = code.trimmingCharacters(in: .whitespaces)
        let name = name.trimmingCharacters(in: .whitespaces)
        let id = name.isEmpty ? nil : name.lowercased().replacingOccurrences(of: " ", with: "-")
        Task {
            do {
                let host = try await HostPairing.pair(url: url, code: code, id: id, name: name.isEmpty ? nil : name)
                result = (true, "Paired \(host.displayName). Glance connects to it after a restart.")
            } catch {
                result = (false, "Pairing failed: \(error)")
            }
            busy = false
        }
    }
}
#endif
