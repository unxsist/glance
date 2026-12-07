#if canImport(AppKit) && canImport(SwiftUI)
import AppKit
import GlanceCore
import GlanceRuntime
import SwiftUI

/// The menu bar icon: a board glyph and the number of running agents; a
/// bell and the count when something waits on you.
struct MenuBarLabel: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let s = model.summary
        let need = s.attention + s.agentQuestions
        HStack(spacing: 3) {
            Image(systemName: need > 0 ? "bell.badge.fill" : "rectangle.inset.filled")
            if need > 0 {
                Text("\(need)").monospacedDigit()
            } else if s.running > 0 {
                Text("\(s.running)").monospacedDigit()
            }
        }
        .accessibilityLabel(need > 0 ? "Glance: \(need) waiting on you, \(s.running) agents running" : "Glance: \(s.running) agents running")
        .task {
            // The label exists from launch on, so it is where launch options
            // that open windows take effect.
            guard let tab = model.launch.studioTab else { return }
            model.tab = tab
            openStudio(openWindow)
            if let dir = model.launch.captureDir {
                CaptureRun(model: model, dir: dir).start()
            }
        }
    }
}

@MainActor
func openStudio(_ openWindow: OpenWindowAction) {
    openWindow(id: StudioWindow.id)
    NSApp.activate()
}

struct MenuPanel: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let s = model.summary
        let need = s.attention + s.agentQuestions
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                if let wordmark = Art.image("wordmark", tone: .accent, theme: palette.theme) {
                    Image(nsImage: wordmark).resizable().interpolation(.high).aspectRatio(contentMode: .fit).frame(height: 22)
                }
                Spacer()
                Text(AppInfo.version).font(HUDFont.mono(11)).foregroundStyle(palette.dim)
            }

            HStack(spacing: 0) {
                Stat(value: "\(s.running)", label: "Running", tone: .accent).frame(maxWidth: .infinity, alignment: .leading)
                Stat(value: "\(need)", label: "Need you", tone: need > 0 ? .warn : .dim).frame(maxWidth: .infinity, alignment: .leading)
                Stat(value: Format.cost(s.costPerHour), label: "Per hour", tone: .ok).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(PaintedFrame(name: need > 0 ? "panel-alert" : "panel", tone: need > 0 ? .warn : .accent))

            let waiting = model.cockpit.attention.prefix(3)
            if !waiting.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(waiting)) { item in
                        let session = model.cockpit.session(item.session)
                        HStack(spacing: 8) {
                            Portrait(id: item.session.id, size: 26)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(session?.displayTitle ?? "Session").font(HUDFont.label(12, bold: true)).lineLimit(1)
                                Text(session?.activityLine ?? "").font(HUDFont.label(11)).foregroundStyle(palette.warn).lineLimit(1)
                            }
                        }
                    }
                }
            }

            if s.hosts.contains(where: { !$0.isLive }) {
                ForEach(s.hosts.filter { !$0.isLive }, id: \.id) { host in
                    HStack(spacing: 6) {
                        StatusDot(tone: .warn, size: 6)
                        Text("\(host.name): \(host.connection)").font(HUDFont.label(11)).foregroundStyle(palette.dim)
                    }
                }
            }

            Caption(text: "Boards")
            if model.liveBoards.isEmpty {
                Text("No boards. Plug one in, or add a virtual one.").font(HUDFont.label(12)).foregroundStyle(palette.dim)
            }
            ForEach(model.liveBoards) { board in
                BoardMenuRow(board: board)
            }

            HStack(spacing: 8) {
                Button("Studio") { openStudio(openWindow) }
                    .buttonStyle(HUDButtonStyle(compact: true))
                    .keyboardShortcut("s")
                Button("+ Virtual") {
                    model.addVirtualBoard()
                    model.tab = .boards
                    openStudio(openWindow)
                }
                .buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .buttonStyle(HUDButtonStyle(tone: .danger, compact: true))
                    .keyboardShortcut("q")
            }
        }
        .padding(16)
        .frame(width: 340)
        .background(palette.background)
        .foregroundStyle(palette.text)
        .preferredColorScheme(.dark)
    }
}

private struct BoardMenuRow: View {
    let board: BoardSnapshot
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette
    @State private var brightness = 1.0

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                StatusDot(tone: .of(board.status), size: 7)
                Text(board.name).font(HUDFont.label(13, bold: true))
                if board.attention > 0 { Chip(text: "!\(board.attention)", tone: .warn) }
                Spacer()
                Menu {
                    ForEach(board.pages) { page in
                        Button(page.name) { model.engine.showPage(board.id, page: page.id) }
                    }
                } label: {
                    Text(model.pageName(board.page)).font(HUDFont.label(11))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            HStack(spacing: 6) {
                Image(systemName: "sun.min").font(.system(size: 10)).foregroundStyle(palette.dim)
                Slider(value: $brightness, in: 0...1) { editing in
                    if !editing { model.engine.setBrightness(board.id, brightness) }
                }
                .controlSize(.mini)
                Image(systemName: "sun.max").font(.system(size: 10)).foregroundStyle(palette.dim)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(PaintedFrame(name: "row", tone: .dim).opacity(0.6))
        .onAppear { brightness = board.settings.brightness }
    }
}
#endif
