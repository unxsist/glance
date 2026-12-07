#if canImport(AppKit) && canImport(SwiftUI)
import AppKit
import GlanceCore
import GlanceRuntime
import SwiftUI

struct SettingsTab: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette
    @State private var loginOn = LoginItem.isOn
    @State private var loginError: String?
    @State private var port = ""

    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 16) {
                    HUDPanel(title: "Look") {
                        Caption(text: "Theme for every board that has none of its own, and for this window")
                        HStack(spacing: 12) {
                            ForEach(Theme.all, id: \.name) { theme in
                                ThemeCard(theme: theme, selected: model.config.theme.lowercased() == theme.name.lowercased()) {
                                    model.setTheme(theme.name.lowercased())
                                }
                            }
                        }
                    }
                    HUDPanel(title: "Startup") {
                        HUDToggle(label: "Open at login", detail: LoginItem.statusText, isOn: Binding(get: { loginOn }, set: { on in
                            do {
                                try LoginItem.set(on)
                                loginError = nil
                            } catch {
                                loginError = error.localizedDescription
                            }
                            loginOn = LoginItem.isOn
                        }))
                        if let loginError { Text(loginError).font(HUDFont.label(11)).foregroundStyle(palette.danger) }
                    }
                    HUDPanel(title: "Folders") {
                        FolderRow(label: "Media", detail: "Pictures and GIFs for the media page",
                                  path: model.config.mediaFolder ?? "~/Pictures/Glance (default)") { url in
                            model.engine.updateConfiguration { $0.mediaFolder = url.path }
                        }
                        FolderRow(label: "Widgets", detail: "Scripts that become pages",
                                  path: model.config.widgetFolder ?? "~/.config/glance/widgets (default)") { url in
                            model.engine.updateConfiguration { $0.widgetFolder = url.path }
                        }
                        Fact(key: "Config", value: model.engine.configURL.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"), mono: true)
                        Button("Show config file") { NSWorkspace.shared.activateFileViewerSelecting([model.engine.configURL]) }
                            .buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
                    }
                    HUDPanel(title: "Control server") {
                        HUDToggle(label: "Let agents use the boards", detail: "The HTTP API behind glancectl and MCP", isOn: Binding(
                            get: { model.config.control.enabled }, set: { on in model.engine.updateConfiguration { $0.control.enabled = on } }))
                        HUDToggle(label: "Listen on the local network", detail: "For agents on other machines; the token is still required", isOn: Binding(
                            get: { model.config.control.lan }, set: { on in model.engine.updateConfiguration { $0.control.lan = on } }))
                        HStack {
                            Caption(text: "Port").frame(width: 92, alignment: .leading)
                            TextField("47474", text: $port)
                                .textFieldStyle(.roundedBorder).font(HUDFont.mono(12)).frame(width: 90)
                                .onSubmit {
                                    if let p = UInt16(port), p > 0 { model.engine.updateConfiguration { $0.control.port = p } }
                                }
                            Spacer()
                        }
                        .onAppear { port = String(model.config.control.port) }
                    }
                    HUDPanel(title: "Night") {
                        Text("Boards with night dim turn down to \(Int(model.config.night.level * 100))% from \(clock(model.config.night.start)) to \(clock(model.config.night.end)).")
                            .font(HUDFont.label(12)).foregroundStyle(palette.dim)
                        Slider(value: Binding(get: { model.config.night.level }, set: { v in model.engine.updateConfiguration { $0.night.level = v } }), in: 0...1)
                    }
                }
                VStack(alignment: .leading, spacing: 16) {
                    MirrorPanel()
                    HUDPanel(title: "About") {
                        Fact(key: "Version", value: "\(AppInfo.version) (build \(AppInfo.build))")
                        Fact(key: "Logs", value: AppPaths.logFile.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"), mono: true)
                        HStack {
                            Button("Open log") { NSWorkspace.shared.open(AppPaths.logFile) }.buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
                            Button("Restart Glance") { Relaunch.now() }.buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
                        }
                        Text("Something wrong? Run this in Terminal and send us the output:").font(HUDFont.label(11)).foregroundStyle(palette.dim)
                        CodeBlock(text: "\(Bundle.main.executablePath ?? "Glance") --doctor")
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
        }
        .scrollIndicators(.hidden)
    }

    private func clock(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60, minutes % 60) }
}

private struct ThemeCard: View {
    @Environment(\.palette) private var palette
    let theme: Theme
    let selected: Bool
    let action: () -> Void

    var body: some View {
        let p = Palette(theme: theme)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                if let wordmark = Art.image("wordmark", tone: .accent, theme: theme) {
                    Image(nsImage: wordmark).resizable().interpolation(.high).aspectRatio(contentMode: .fit).frame(height: 22)
                }
                HStack(spacing: 3) {
                    ForEach([p.accent, p.accent2, p.ok, p.warn, p.danger].indices, id: \.self) { i in
                        [p.accent, p.accent2, p.ok, p.warn, p.danger][i].frame(width: 16, height: 6)
                    }
                }
                Text(theme.name.uppercased()).font(HUDFont.display(11, .heavy)).tracking(1.5)
                    .foregroundStyle(selected ? p.accent : palette.dim)
            }
            .padding(14)
            .background(p.background)
            .background(PaintedFrame(name: selected ? "panel-hi" : "panel", tone: .accent).environment(\.palette, p))
        }
        .buttonStyle(.plain)
    }
}

private struct FolderRow: View {
    @Environment(\.palette) private var palette
    let label: String
    let detail: String
    let path: String
    let choose: (URL) -> Void

    var body: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 1) {
                Text(label).font(HUDFont.label(13))
                Text(path).font(HUDFont.mono(11)).foregroundStyle(palette.dim).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.canCreateDirectories = true
                panel.message = detail
                if panel.runModal() == .OK, let url = panel.url { choose(url) }
            }
            .buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
        }
    }
}

// MARK: - Screen mirror

private struct MirrorPanel: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette
    @State private var settings = ScreenMirror.settings
    @State private var allowed = ScreenCapture.allowed

    var body: some View {
        let screens = NSScreen.screens
        let display = screens.first { $0.displayID == settings.display } ?? NSScreen.main ?? screens.first
        HUDPanel(title: "Screen mirror", tone: allowed ? .accent : .warn, highlighted: !allowed) {
            Text("A page that shows part of this Mac's screen on a board. Add it to a board under Boards > Pages.")
                .font(HUDFont.label(12)).foregroundStyle(palette.text.opacity(0.85))
            if !allowed {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Needs screen recording permission.").font(HUDFont.label(13, bold: true)).foregroundStyle(palette.warn)
                    Text("Glance is signed on your Mac, not by Apple, so every update looks like a new app to macOS. If Glance is already listed in System Settings and switched on, that entry belongs to the old version: remove it with the minus button, then allow the new one.")
                        .font(HUDFont.label(11)).foregroundStyle(palette.dim)
                    HStack {
                        Button("Allow screen recording") {
                            ScreenCapture.requestPermission()
                            allowed = ScreenCapture.allowed
                        }
                        .buttonStyle(HUDButtonStyle(tone: .warn, compact: true))
                        Button("Open System Settings") { ScreenCapture.openSettings() }
                            .buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
                        Button("Restart Glance") { Relaunch.now() }
                            .buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
                            .help("macOS applies a new permission after a restart")
                    }
                    CodeBlock(text: "tccutil reset ScreenCapture \(Bundle.main.bundleIdentifier ?? "io.github.unxsist.glance")")
                }
            }
            if screens.count > 1 {
                Picker("Display", selection: Binding(get: { settings.display ?? display?.displayID ?? 0 }, set: { settings.display = $0; save() })) {
                    ForEach(screens, id: \.displayID) { s in Text(s.localizedName).tag(s.displayID) }
                }
                .font(HUDFont.label(12))
            }
            Caption(text: "Region · drag the frame")
            RegionEditor(settings: $settings, aspect: display.map { $0.frame.width / max(1, $0.frame.height) } ?? 16 / 10, onCommit: save)
                .frame(height: 190)
            HStack {
                Caption(text: "Size").frame(width: 60, alignment: .leading)
                Slider(value: Binding(get: { settings.w }, set: { resize($0, display: display) }), in: 0.1...1) { editing in
                    if !editing { save() }
                }
            }
            HStack {
                Caption(text: "Look").frame(width: 60, alignment: .leading)
                Picker("", selection: Binding(get: { settings.look }, set: { settings.look = $0; save() })) {
                    Text("Holo (light on the link)").tag(MirrorSettings.Look.holo)
                    Text("Colour").tag(MirrorSettings.Look.color)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            HStack {
                Caption(text: "Rate").frame(width: 60, alignment: .leading)
                Stepper("\(settings.fps) per second", value: Binding(get: { settings.fps }, set: { settings.fps = $0; save() }), in: 1...10)
                    .font(HUDFont.label(12))
            }
            Text("A colour photo costs about a second on the USB link; holo posterises into the theme's colours and keeps up.")
                .font(HUDFont.label(11)).foregroundStyle(palette.dim)
            HStack {
                Button("Show on a board") { show() }.buttonStyle(HUDButtonStyle(compact: true)).disabled(model.liveBoards.isEmpty)
                Spacer()
            }
        }
        .onAppear { allowed = ScreenCapture.allowed }
    }

    /// Keeps the region 4:3 in display pixels, so nothing is stretched.
    private func resize(_ w: Double, display: NSScreen?) {
        let aspect = display.map { $0.frame.width / max(1, $0.frame.height) } ?? 16 / 10
        settings.w = w
        settings.h = min(1, w * Double(aspect) * 3 / 4)
        settings.clamp()
    }

    private func save() {
        ScreenMirror.settings = settings
        settings = ScreenMirror.settings
    }

    private func show() {
        guard let board = model.board(model.selectedBoard) ?? model.liveBoards.first else { return }
        if !board.pages.contains(where: { $0.id == ScreenMirror.pageID }) { model.addPage(board, ScreenMirror.pageID) }
        model.engine.showPage(board.id, page: ScreenMirror.pageID)
        model.selectedBoard = board.id
        model.tab = .boards
    }
}

/// The display as an outline with the captured region as a draggable frame.
private struct RegionEditor: View {
    @Binding var settings: MirrorSettings
    let aspect: CGFloat
    let onCommit: () -> Void
    @Environment(\.palette) private var palette
    @State private var start: (x: Double, y: Double)?

    var body: some View {
        GeometryReader { proxy in
            let fit = fitted(proxy.size)
            ZStack(alignment: .topLeading) {
                Rectangle().fill(palette.background).frame(width: fit.width, height: fit.height)
                    .overlay(Rectangle().strokeBorder(palette.edge, lineWidth: 1))
                Text("DISPLAY").font(HUDFont.label(10, bold: true)).foregroundStyle(palette.dim).padding(6)
                PaintedFrame(name: "panel-hi", tone: .accent, scale: 0.5)
                    .frame(width: max(20, settings.w * fit.width), height: max(15, settings.h * fit.height))
                    .overlay(Text("320×240").font(HUDFont.mono(10)).foregroundStyle(palette.accent))
                    .offset(x: settings.x * fit.width, y: settings.y * fit.height)
                    .gesture(DragGesture()
                        .onChanged { v in
                            if start == nil { start = (settings.x, settings.y) }
                            guard let s = start else { return }
                            settings.x = s.x + Double(v.translation.width / fit.width)
                            settings.y = s.y + Double(v.translation.height / fit.height)
                            settings.clamp()
                        }
                        .onEnded { _ in
                            start = nil
                            onCommit()
                        })
            }
            .frame(width: fit.width, height: fit.height)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func fitted(_ size: CGSize) -> CGSize {
        let w = min(size.width, size.height * aspect)
        return CGSize(width: w, height: w / aspect)
    }
}

extension NSScreen {
    var displayID: UInt32 {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}
#endif
