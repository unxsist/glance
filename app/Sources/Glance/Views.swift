#if canImport(AppKit) && canImport(SwiftUI)
import AppKit
import GlanceCockpit
import GlanceCore
import SwiftUI

// MARK: - Menu bar

struct MenuBarLabel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let running = model.snapshot.runningSessionIDs.count
        HStack(spacing: 3) {
            Image(systemName: "rectangle.inset.filled")
            if running > 0 { Text("\(running)").monospacedDigit() }
        }
        .accessibilityLabel("Glance, \(running) agents running")
    }
}

struct MenuPanel: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Glance").font(.headline)
                Spacer()
                Text(AppInfo.version).font(.caption).foregroundStyle(.secondary)
            }

            StatusLine(
                symbol: "cable.connector",
                ok: !model.snapshot.boards.isEmpty,
                text: boardsText
            )
            StatusLine(
                symbol: "sparkles",
                ok: model.snapshot.openCode.isConnected,
                text: openCodeText(model.snapshot)
            )

            if !model.snapshot.runningSessions.isEmpty {
                Divider()
                ForEach(model.snapshot.runningSessions.prefix(5)) { session in
                    SessionRow(session: session, running: true)
                }
            }

            Divider()
            HStack {
                Button("Open Studio") {
                    openWindow(id: "studio")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 320)
    }

    private var boardsText: String {
        let count = model.snapshot.boards.count
        switch count {
        case 0: return "No board on USB"
        case 1: return "1 board on USB"
        default: return "\(count) boards on USB"
        }
    }
}

// MARK: - Studio window

struct StudioView: View {
    enum Section: String, CaseIterable, Identifiable {
        case boards = "Boards"
        case agents = "Agents"

        var id: String { rawValue }
        var symbol: String { self == .boards ? "rectangle.inset.filled" : "sparkles" }
    }

    @ObservedObject var model: AppModel
    @State private var section: Section? = .boards

    var body: some View {
        NavigationSplitView {
            List(Section.allCases, selection: $section) { item in
                Label(item.rawValue, systemImage: item.symbol).tag(item)
            }
            .navigationSplitViewColumnWidth(min: 150, ideal: 170)
        } detail: {
            switch section ?? .boards {
            case .boards: BoardsPane(snapshot: model.snapshot)
            case .agents: AgentsPane(snapshot: model.snapshot)
            }
        }
        .frame(minWidth: 620, minHeight: 380)
    }
}

struct BoardsPane: View {
    let snapshot: Snapshot

    var body: some View {
        if snapshot.ports.isEmpty {
            ContentUnavailableView(
                "No serial devices",
                systemImage: "cable.connector.slash",
                description: Text("Plug a board in with a USB-C data cable. Charge-only cables will not show up.")
            )
        } else {
            List(snapshot.ports) { port in
                HStack {
                    Image(systemName: port.likelyBoard ? "rectangle.inset.filled" : "questionmark.square.dashed")
                        .foregroundStyle(port.likelyBoard ? Color.accentColor : Color.secondary)
                    VStack(alignment: .leading) {
                        Text(port.name).font(.body.monospaced())
                        Text(port.likelyBoard ? "USB serial bridge, probably a board" : "Other serial device")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(port.path).font(.caption.monospaced()).foregroundStyle(.tertiary)
                }
                .padding(.vertical, 2)
            }
            .navigationTitle("Boards")
        }
    }
}

struct AgentsPane: View {
    let snapshot: Snapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StatusLine(symbol: "sparkles", ok: snapshot.openCode.isConnected, text: openCodeText(snapshot))
                .padding(12)
            Divider()
            if snapshot.sessions.isEmpty {
                ContentUnavailableView(
                    snapshot.openCode.isConnected ? "No sessions yet" : "OpenCode not connected",
                    systemImage: "sparkles",
                    description: Text(
                        snapshot.openCode.isConnected
                            ? "Start a session in OpenCode and it appears here."
                            : "Glance reads ~/.local/state/opencode/service.json to find the OpenCode 2 server."
                    )
                )
            } else {
                List(snapshot.sessions) { session in
                    SessionRow(session: session, running: snapshot.runningSessionIDs.contains(session.id))
                }
            }
        }
        .navigationTitle("Agents")
    }
}

// MARK: - Shared pieces

struct StatusLine: View {
    let symbol: String
    let ok: Bool
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).frame(width: 18)
            Text(text).lineLimit(2)
            Spacer()
            Circle().fill(ok ? Color.green : Color.secondary.opacity(0.5)).frame(width: 8, height: 8)
        }
        .font(.callout)
    }
}

struct SessionRow: View {
    let session: SessionInfo
    let running: Bool

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(running ? Color.green : Color.secondary.opacity(0.4)).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(session.displayTitle).lineLimit(1)
                Text(session.projectName).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                if let cost = session.cost { Text(Format.cost(cost)).monospacedDigit() }
                if let tokens = session.tokens {
                    Text(Format.tokens(tokens.total) + " tok").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

func openCodeText(_ snapshot: Snapshot) -> String {
    switch snapshot.openCode {
    case .notFound: return "OpenCode server not found"
    case .unreachable(_, let reason): return "OpenCode unreachable: \(reason)"
    case .connected(_, let version):
        let running = snapshot.runningSessionIDs.count
        return "OpenCode \(version) · \(running) running of \(snapshot.sessions.count)"
    }
}
#endif
