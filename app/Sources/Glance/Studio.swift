#if canImport(AppKit) && canImport(SwiftUI)
import AppKit
import GlanceCore
import GlanceRuntime
import SwiftUI

enum StudioWindow {
    static let id = "studio"
    static let title = "Glance Studio"

    /// The studio's NSWindow, once SwiftUI has made it.
    @MainActor static var window: NSWindow? {
        NSApp.windows.first { $0.title == title || $0.identifier?.rawValue.hasPrefix(id) == true }
    }
}

enum StudioTab: String, CaseIterable, Identifiable {
    case boards, wall, wifi, agents, make, deck, widgets, flash, access, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .boards: return "Boards"
        case .wall: return "Wall"
        case .wifi: return "Wi-Fi"
        case .make: return "Make a page"
        case .deck: return "Deck"
        case .agents: return "Agents"
        case .flash: return "Flash"
        case .access: return "Agent access"
        case .widgets: return "Widgets"
        case .settings: return "Settings"
        }
    }

    /// A glyph from the HUD kit.
    var icon: String {
        switch self {
        case .boards: return "usb"
        case .wall: return "monitor"
        case .wifi: return "network"
        case .make: return "sparkle"
        case .deck: return "keyboard"
        case .agents: return "agent"
        case .flash: return "bolt"
        case .access: return "link"
        case .widgets: return "task"
        case .settings: return "settings"
        }
    }

    var subtitle: String {
        switch self {
        case .boards: return "Live mirrors. Click and drag on a screen to touch it; drop a picture or a video on one to show it."
        case .wall: return "Several boards as one screen: where each one sits, the spacing, and what the wall shows."
        case .wifi: return "Boards that run from any charger: set one up while it is plugged in."
        case .make: return "Describe a page; your coding agent writes it, Glance checks it, you approve the code."
        case .deck: return "The keys on the deck page: what each one does, and which ones you have approved."
        case .agents: return "OpenCode, Claude Code and Codex: sessions, what waits on you, and the hooks that report them."
        case .flash: return "Put the Glance firmware on a new board."
        case .access: return "Let agents use the screens: control API, MCP and glancectl."
        case .widgets: return "Your own pages, as scripts."
        case .settings: return "Look, startup, folders, the control server and the screen mirror."
        }
    }
}

struct StudioView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let palette = model.palette
        HStack(spacing: 0) {
            Sidebar()
                .frame(width: 228)
            Rectangle().fill(palette.edge.opacity(0.6)).frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                TabHeader(tab: model.tab)
                    .padding(.horizontal, 22)
                    .padding(.top, 18)
                    .padding(.bottom, 10)
                Group {
                    switch model.tab {
                    case .boards: BoardsTab()
                    case .wall: WallTab()
                    case .wifi: WirelessTab()
                    case .make: MakeTab()
                    case .deck: DeckTab()
                    case .agents: AgentsTab()
                    case .flash: FlashTab()
                    case .access: AccessTab()
                    case .widgets: WidgetsTab()
                    case .settings: SettingsTab()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(minWidth: 1040, minHeight: 680)
        .background(StudioBackground())
        .environment(\.palette, palette)
        .foregroundStyle(palette.text)
        .tint(palette.accent)
        .preferredColorScheme(.dark)
        .font(HUDFont.label(13))
        // AppKit focuses the first text field of a new window, which would
        // leave the board's name selected; start, and change tabs, unfocused.
        .onAppear { clearFocus() }
        .onChange(of: model.tab) { clearFocus() }
    }

    private func clearFocus() {
        DispatchQueue.main.async { StudioWindow.window?.makeFirstResponder(nil) }
    }
}

/// The board's own backdrop, big: the dark theme fill and the painted
/// backplate's corner brackets around the whole window.
struct StudioBackground: View {
    @Environment(\.palette) private var palette

    var body: some View {
        ZStack {
            palette.background
            PaintedFrame(name: "backplate", tone: .accent, scale: 1.5)
                .opacity(0.55)
                .padding(6)
        }
        .ignoresSafeArea()
    }
}

private struct TabHeader: View {
    @Environment(\.palette) private var palette
    let tab: StudioTab

    var body: some View {
        HStack(spacing: 14) {
            HUDIcon(name: tab.icon, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(tab.title.uppercased())
                    .font(HUDFont.display(20, .heavy))
                    .tracking(2)
                    .foregroundStyle(palette.accent)
                Text(tab.subtitle)
                    .font(HUDFont.label(12))
                    .foregroundStyle(palette.dim)
            }
            Spacer()
        }
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .frame(height: 58)
        .background(PaintedFrame(name: "header", tone: .accent, scale: 1.6))
    }
}

private struct Sidebar: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 4) {
                if let wordmark = Art.image("wordmark", tone: .accent, theme: palette.theme) {
                    Image(nsImage: wordmark).resizable().interpolation(.high).aspectRatio(contentMode: .fit).frame(width: 176)
                } else {
                    Text("GLANCE").font(HUDFont.display(26, .black)).foregroundStyle(palette.accent)
                }
                Text("STUDIO · \(AppInfo.version)")
                    .font(HUDFont.label(10, bold: true)).tracking(2.5).foregroundStyle(palette.dim)
                    .padding(.leading, 4)
            }
            .padding(.top, 34)
            .padding(.bottom, 22)
            .padding(.horizontal, 18)

            ForEach(StudioTab.allCases) { tab in
                SidebarItem(tab: tab, selected: model.tab == tab, badge: badge(for: tab)) { model.tab = tab }
            }
            Spacer()
            SidebarStatus()
                .padding(.horizontal, 14)
                .padding(.bottom, 18)
        }
    }

    private func badge(for tab: StudioTab) -> (String, HUD.Tone)? {
        switch tab {
        case .boards:
            let live = model.boards.filter { $0.status == .live }.count
            return live > 0 ? ("\(live)", .ok) : nil
        case .agents:
            let need = model.summary.attention + model.summary.agentQuestions
            if need > 0 { return ("\(need)", .warn) }
            return model.summary.running > 0 ? ("\(model.summary.running)", .accent) : nil
        case .widgets:
            let failed = model.widgets.filter { if case .failed = $0.state { return true } else { return false } }.count
            return failed > 0 ? ("\(failed)", .danger) : nil
        case .flash:
            return model.flash.contains { $0.phase == .running } ? ("…", .warn) : nil
        case .access:
            return model.control.running ? nil : ("OFF", .dim)
        case .wall:
            return model.wall.map { ($0.mode == "split" ? "\($0.boards.count)" : "ON", .accent) }
        case .wifi:
            let n = model.wireless.filter { $0.link == .wifi }.count
            return n > 0 ? ("\(n)", .ok) : nil
        case .make:
            if model.makeJobs.contains(where: { $0.status == .ready }) { return ("READY", .warn) }
            if let job = model.makeJobs.first(where: { $0.status == .working }) { return ("\(Int(job.progress * 100))%", .accent2) }
            return nil
        case .deck:
            let n = model.deckPendingApprovals
            return n > 0 ? ("\(n) NEW", .warn) : nil
        case .settings:
            return nil
        }
    }
}

private struct SidebarItem: View {
    @Environment(\.palette) private var palette
    let tab: StudioTab
    let selected: Bool
    let badge: (String, HUD.Tone)?
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                HUDIcon(name: tab.icon, tone: selected ? .accent : .dim, size: 20)
                Text(tab.title.uppercased())
                    .font(HUDFont.label(12, bold: true))
                    .tracking(1.2)
                    .foregroundStyle(selected ? palette.text : (hover ? palette.text.opacity(0.85) : palette.dim))
                Spacer()
                if let badge { Chip(text: badge.0, tone: badge.1) }
            }
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background {
                if selected {
                    PaintedFrame(name: "tab-on", tone: .accent)
                } else if hover {
                    PaintedFrame(name: "tab", tone: .dim).opacity(0.7)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .onHover { hover = $0 }
    }
}

private struct SidebarStatus: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette

    var body: some View {
        let s = model.summary
        let need = s.attention + s.agentQuestions
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Stat(value: "\(s.running)", label: "Running", tone: .accent)
                Stat(value: "\(need)", label: "Need you", tone: need > 0 ? .warn : .dim)
            }
            Rectangle().fill(palette.edge.opacity(0.5)).frame(height: 1)
            HStack(spacing: 6) {
                StatusDot(tone: model.control.running ? .ok : .danger, size: 6)
                Text(model.control.running ? "CONTROL API \(model.control.url.flatMap { URL(string: $0)?.port }.map(String.init) ?? "")" : "CONTROL API OFF")
                    .font(HUDFont.label(10, bold: true)).tracking(1).foregroundStyle(palette.dim)
            }
            HStack(spacing: 6) {
                let live = model.boards.filter { $0.status == .live }.count
                StatusDot(tone: live > 0 ? .ok : .dim, size: 6)
                Text("\(live) OF \(model.liveBoards.count) BOARDS LIVE")
                    .font(HUDFont.label(10, bold: true)).tracking(1).foregroundStyle(palette.dim)
            }
        }
        .padding(14)
        .background(PaintedFrame(name: "panel", tone: .dim))
    }
}

/// A big number over a caption.
struct Stat: View {
    @Environment(\.palette) private var palette
    var value: String
    var label: String
    var tone: HUD.Tone = .accent
    var size: CGFloat = 24

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(HUDFont.display(size, .heavy)).foregroundStyle(palette.tone(tone)).monospacedDigit()
            Caption(text: label)
        }
    }
}

/// Key and value in a facts table.
struct Fact: View {
    @Environment(\.palette) private var palette
    var key: String
    var value: String
    var tone: HUD.Tone?
    var mono = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Caption(text: key).frame(width: 92, alignment: .leading)
            Text(value)
                .font(mono ? HUDFont.mono(12) : HUDFont.label(12))
                .foregroundStyle(tone.map { palette.tone($0) } ?? palette.text)
                .textSelection(.enabled)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
    }
}

/// A toggle drawn as an ON/OFF key.
struct HUDToggle: View {
    @Environment(\.palette) private var palette
    var label: String
    var detail: String?
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 1) {
                Text(label).font(HUDFont.label(13))
                if let detail { Text(detail).font(HUDFont.label(11)).foregroundStyle(palette.dim) }
            }
            Spacer()
            Toggle("", isOn: $isOn).toggleStyle(.switch).labelsHidden().controlSize(.small)
        }
    }
}

/// Copies text to the pasteboard and says so for a moment.
struct CopyButton: View {
    var text: String
    var label = "Copy"
    @State private var copied = false

    var body: some View {
        Button(copied ? "Copied" : label) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
        }
        .buttonStyle(HUDButtonStyle(tone: copied ? .ok : .accent, compact: true))
    }
}

/// A block of monospaced text, selectable, on a dark plate.
struct CodeBlock: View {
    @Environment(\.palette) private var palette
    var text: String

    var body: some View {
        Text(text)
            .font(HUDFont.mono(12))
            .foregroundStyle(palette.text)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(palette.background.opacity(0.85))
            .overlay(Rectangle().strokeBorder(palette.edge.opacity(0.7), lineWidth: 1))
    }
}
#endif
