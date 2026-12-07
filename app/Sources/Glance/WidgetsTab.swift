#if canImport(AppKit) && canImport(SwiftUI)
import AppKit
import GlanceCore
import GlanceRuntime
import SwiftUI

struct WidgetsTab: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette
    @State private var message: (ok: Bool, text: String)?

    var body: some View {
        let folder = model.engine.widgetManager.folder
        HStack(alignment: .top, spacing: 18) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if model.widgets.isEmpty {
                        HUDPanel(title: "No widgets yet", tone: .dim) {
                            Text("Every script in the widget folder becomes a page on every board: TypeScript, JavaScript, Python, shell, anything executable. It prints one JSON line per frame. Install the examples to see how.")
                                .font(HUDFont.label(12)).foregroundStyle(palette.dim)
                        }
                    }
                    ForEach(model.widgets) { widget in
                        WidgetRow(widget: widget, onBoard: boardShowing(widget.id))
                    }
                }
                .padding(.leading, 22)
                .padding(.vertical, 12)
            }
            .scrollIndicators(.hidden)
            VStack(alignment: .leading, spacing: 16) {
                HUDPanel(title: "Folder") {
                    Text(folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).font(HUDFont.mono(12)).textSelection(.enabled)
                    HStack {
                        Button("Open folder") {
                            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(folder)
                        }
                        .buttonStyle(HUDButtonStyle(compact: true))
                        Button("Install examples") { install(folder) }
                            .buttonStyle(HUDButtonStyle(tone: .accent2, compact: true))
                            .disabled(AppPaths.widgetExamples == nil)
                    }
                    if let message {
                        Text(message.text).font(HUDFont.label(12)).foregroundStyle(message.ok ? palette.ok : palette.danger)
                    }
                    Text("Saving a script reloads it. Widgets show up on every board; remove one from a board under Boards > Pages.")
                        .font(HUDFont.label(11)).foregroundStyle(palette.dim)
                }
                RuntimesPanel()
                HUDPanel(title: "The contract") {
                    CodeBlock(text: """
                        #!/bin/sh
                        # glance: interval=30 title="Uptime"
                        echo '[{"op":"header","title":"UPTIME"},
                          {"op":"text","text":"'"$(uptime)"'",
                           "x":12,"y":40,"font":"label"}]'
                        """)
                    Text("Touches arrive on stdin as JSON lines. docs/widgets.md has every draw command.")
                        .font(HUDFont.label(11)).foregroundStyle(palette.dim)
                }
            }
            .frame(width: 380)
            .padding(.trailing, 22)
            .padding(.vertical, 12)
        }
    }

    private func boardShowing(_ page: String) -> String? {
        model.boards.first { $0.page == page }?.name
    }

    private func install(_ folder: URL) {
        do {
            let r = try WidgetExamples.install(to: folder)
            if r.installed.isEmpty {
                message = (true, "The examples are already there (\(r.skipped.joined(separator: ", "))).")
            } else {
                message = (true, "Installed \(r.installed.joined(separator: ", ")).")
            }
            DispatchQueue.global().async { [engine = model.engine] in engine.widgetManager.scanNow() }
        } catch {
            message = (false, "Could not install them: \(error.localizedDescription)")
        }
    }
}

private struct WidgetRow: View {
    let widget: WidgetSnapshot
    let onBoard: String?
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette

    var body: some View {
        let (label, tone, detail) = state
        HStack(alignment: .top, spacing: 12) {
            HUDIcon(name: "task", tone: tone, size: 24).padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(widget.title).font(HUDFont.label(14, bold: true))
                    Text(widget.id).font(HUDFont.mono(11)).foregroundStyle(palette.dim)
                    Spacer()
                    if let onBoard { Chip(text: "on \(onBoard)", tone: .accent) }
                    Chip(text: label, tone: tone)
                }
                Text(widget.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).font(HUDFont.mono(11)).foregroundStyle(palette.dim)
                Text("\(widget.runs) run\(widget.runs == 1 ? "" : "s") · \(widget.frames) frame\(widget.frames == 1 ? "" : "s")\(detail.map { " · \($0)" } ?? "")")
                    .font(HUDFont.label(11)).foregroundStyle(palette.dim)
                if case .failed(let why, _) = widget.state {
                    Text(why).font(HUDFont.label(12)).foregroundStyle(palette.danger)
                }
                if !widget.lastStderr.isEmpty, isFailed {
                    CodeBlock(text: widget.lastStderr.suffix(6).joined(separator: "\n"))
                }
                HStack(spacing: 8) {
                    Button("Show on a board") { show() }.buttonStyle(HUDButtonStyle(compact: true))
                        .disabled(model.liveBoards.isEmpty)
                    Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: widget.path)]) }
                        .buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
                }
            }
        }
        .padding(14)
        .background(PaintedFrame(name: isFailed ? "panel-alert" : "panel", tone: isFailed ? .danger : .dim))
    }

    private var isFailed: Bool {
        if case .failed = widget.state { return true }
        return false
    }

    private var state: (String, HUD.Tone, String?) {
        switch widget.state {
        case .starting: return ("Starting", .warn, nil)
        case .running: return ("Running", .ok, nil)
        case .waiting(let next): return ("Waiting", .accent, "next run \(relative(next))")
        case .failed(_, let retry): return ("Failed", .danger, "retry \(relative(retry))")
        }
    }

    private func relative(_ date: Date) -> String {
        let s = Int(date.timeIntervalSinceNow)
        return s <= 0 ? "now" : (s < 60 ? "in \(s)s" : "in \(s / 60)m")
    }

    private func show() {
        let board = model.board(model.selectedBoard) ?? model.liveBoards.first
        guard let board else { return }
        if !board.pages.contains(where: { $0.id == widget.id }) { model.addPage(board, widget.id) }
        model.engine.showPage(board.id, page: widget.id)
        model.selectedBoard = board.id
        model.tab = .boards
    }
}

private struct RuntimesPanel: View {
    @Environment(\.palette) private var palette
    @State private var found: [(String, String?)] = []

    var body: some View {
        HUDPanel(title: "Runtimes") {
            ForEach(found, id: \.0) { name, path in
                HStack {
                    StatusDot(tone: path == nil ? .dim : .ok, size: 6)
                    Text(name).font(HUDFont.mono(12))
                    Spacer()
                    Text(path?.replacingOccurrences(of: NSHomeDirectory(), with: "~") ?? "not found")
                        .font(HUDFont.mono(11)).foregroundStyle(palette.dim).lineLimit(1).truncationMode(.head)
                }
            }
            Text(".ts and .js widgets need bun, node (22.6 or later) or deno.").font(HUDFont.label(11)).foregroundStyle(palette.dim)
        }
        .task {
            let finder = InterpreterFinder()
            found = (InterpreterFinder.javaScriptRuntimes + ["python3"]).map { ($0, finder.find($0)?.path) }
        }
    }
}
#endif
