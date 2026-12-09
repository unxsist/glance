#if canImport(AppKit) && canImport(SwiftUI)
import AppKit
import GlanceCore
import GlanceProtocol
import GlanceRuntime
import SwiftUI

struct BoardsTab: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 430, maximum: 640), spacing: 22, alignment: .top)], alignment: .leading, spacing: 26) {
                    ForEach(model.boards) { board in
                        if board.identified {
                            BoardCard(board: board, feed: model.feed(board.id), selected: model.selectedBoard == board.id)
                        } else {
                            PendingPortCard(board: board)
                        }
                    }
                    AddBoardCard()
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 12)
            }
            .scrollIndicators(.hidden)
            if let board = model.board(model.selectedBoard), board.identified {
                ScrollView {
                    BoardInspector(board: board)
                        .padding(.trailing, 22)
                        .padding(.vertical, 12)
                }
                .scrollIndicators(.hidden)
                .frame(width: 360)
            }
        }
    }
}

// MARK: - Mirror

/// A board in its painted bezel, showing its latest frame. Clicking and
/// dragging on the screen is touching it: the events go through the same
/// path as a touch on the panel.
struct BoardMirror: View {
    let boardID: String
    @ObservedObject var feed: MirrorFeed
    var dimmed = false
    var interactive = true
    @EnvironmentObject private var model: AppModel
    @State private var touching = false

    /// Screen opening in the bezel picture, from `bezel.json`.
    static let geometry: (size: CGSize, screen: CGRect) = {
        var size = CGSize(width: 957, height: 569)
        var screen = CGRect(x: 171, y: 44, width: 640, height: 480)
        if let url = AppPaths.bezelInfo, let data = try? Data(contentsOf: url),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let w = json["width"] as? Double, let h = json["height"] as? Double { size = CGSize(width: w, height: h) }
            if let s = json["screen"] as? [String: Double], let x = s["x"], let y = s["y"], let w = s["width"], let h = s["height"] {
                screen = CGRect(x: x, y: y, width: w, height: h)
            }
        }
        return (size, screen)
    }()

    var body: some View {
        let g = BoardMirror.geometry
        GeometryReader { proxy in
            let k = proxy.size.width / g.size.width
            let screen = CGRect(x: g.screen.minX * k, y: g.screen.minY * k, width: g.screen.width * k, height: g.screen.height * k)
            ZStack(alignment: .topLeading) {
                if let bezel = Art.file(AppPaths.bezel) {
                    Image(nsImage: bezel).resizable().interpolation(.high).frame(width: proxy.size.width, height: proxy.size.height)
                }
                Group {
                    if let image = feed.image {
                        Image(decorative: image, scale: 1).resizable().interpolation(screen.width >= 600 ? .none : .medium)
                    } else {
                        SwiftUI.Color.black
                    }
                }
                .frame(width: screen.width, height: screen.height)
                .overlay(SwiftUI.Color.black.opacity(dimmed ? 0.55 : 0))
                .offset(x: screen.minX, y: screen.minY)
                .gesture(touchGesture(screen.size), including: interactive ? .all : .none)
                .onHover { inside in
                    guard interactive else { return }
                    if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                }
            }
        }
        .aspectRatio(g.size.width / g.size.height, contentMode: .fit)
        .accessibilityLabel("Board screen")
    }

    private func touchGesture(_ size: CGSize) -> some SwiftUI.Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                let p = point(value.location, size)
                if !touching {
                    touching = true
                    model.selectedBoard = boardID
                    model.engine.touch(boardID, .down, at: p)
                } else {
                    model.engine.touch(boardID, .move, at: p)
                }
            }
            .onEnded { value in
                touching = false
                model.engine.touch(boardID, .up, at: point(value.location, size))
            }
    }

    private func point(_ location: CGPoint, _ size: CGSize) -> GlanceCore.Point {
        let x = Int((location.x / max(1, size.width) * CGFloat(Display.width)).rounded(.down))
        let y = Int((location.y / max(1, size.height) * CGFloat(Display.height)).rounded(.down))
        return GlanceCore.Point(max(0, min(Display.width - 1, x)), max(0, min(Display.height - 1, y)))
    }
}

/// Anything shown in the board's painted bezel, in the screen opening:
/// previews of pages that are not on a board yet.
struct BezelFrame<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        let g = BoardMirror.geometry
        GeometryReader { proxy in
            let k = proxy.size.width / g.size.width
            ZStack(alignment: .topLeading) {
                if let bezel = Art.file(AppPaths.bezel) {
                    Image(nsImage: bezel).resizable().interpolation(.high).frame(width: proxy.size.width, height: proxy.size.height)
                }
                content
                    .frame(width: g.screen.width * k, height: g.screen.height * k)
                    .clipped()
                    .offset(x: g.screen.minX * k, y: g.screen.minY * k)
            }
        }
        .aspectRatio(g.size.width / g.size.height, contentMode: .fit)
    }
}

// MARK: - Cards

private struct BoardCard: View {
    let board: BoardSnapshot
    let feed: MirrorFeed
    let selected: Bool
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette
    @AppStorage("glance.dropLook") private var look = MediaLook.colour.rawValue
    @State private var dropping = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            BoardMirror(boardID: board.id, feed: feed, dimmed: board.status != .live && board.status != .connecting)
                .shadow(color: .black.opacity(0.6), radius: 14, y: 8)
                .overlay {
                    if dropping {
                        VStack(spacing: 6) {
                            HUDIcon(name: "camera", tone: .accent, size: 30)
                            Text("SHOW IT ON \(board.name.uppercased())").font(HUDFont.display(13, .heavy)).tracking(1.2)
                            Text(MediaLook(rawValue: look) == .holo ? "holo: the theme's colours, cheapest" : "full colour: sent as JPEG")
                                .font(HUDFont.label(11)).foregroundStyle(palette.dim)
                        }
                        .foregroundStyle(palette.accent)
                        .padding(16)
                        .background(PaintedFrame(name: "toast", tone: .accent))
                    }
                }
                .dropDestination(for: URL.self) { urls, _ in
                    guard let url = urls.first(where: MediaSender.canSend) else { return false }
                    MediaSender.send(url, to: board, look: MediaLook(rawValue: look) ?? .colour, model: model)
                    return true
                } isTargeted: { dropping = $0 }
            HStack(alignment: .center, spacing: 10) {
                StatusDot(tone: .of(board.status))
                VStack(alignment: .leading, spacing: 1) {
                    Text(board.name.uppercased())
                        .font(HUDFont.display(14, .heavy)).tracking(1.5)
                        .foregroundStyle(selected ? palette.accent : palette.text)
                    Text(subtitle).font(HUDFont.label(11)).foregroundStyle(palette.dim).lineLimit(1)
                }
                Spacer()
                Chip(text: board.status.label, tone: .of(board.status))
                if board.attention > 0 { Chip(text: "!\(board.attention)", tone: .warn) }
            }
            HStack(spacing: 8) {
                Button { model.engine.swipe(board.id, .right) } label: { Text("◀ Prev") }
                    .buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
                Button { model.engine.swipe(board.id, .left) } label: { Text("Next ▶") }
                    .buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
                Menu {
                    ForEach(board.pages) { page in
                        Button(page.name) { model.engine.showPage(board.id, page: page.id) }
                    }
                } label: {
                    Text(model.pageName(board.page).uppercased()).font(HUDFont.label(11, bold: true))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Spacer()
                if board.kind == .virtual {
                    Button("Boot") { model.engine.pressButton(board.id) }
                        .buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
                        .help("The BOOT button: a short press shows the next page")
                }
            }
            if let sent = model.sent[board.id] {
                SentRow(board: board, sent: sent)
            } else {
                HStack(spacing: 8) {
                    HUDIcon(name: "camera", tone: .dim, size: 16)
                    Text("Drop a picture or video on the screen to show it here")
                        .font(HUDFont.label(11)).foregroundStyle(palette.dim).lineLimit(1)
                    Spacer()
                    LookPicker(look: $look)
                }
            }
        }
        .padding(16)
        .background(PaintedFrame(name: selected ? "panel-hi" : "panel", tone: selected ? .accent : .dim))
        .contentShape(Rectangle())
        .onTapGesture { model.selectedBoard = board.id }
    }

    private var subtitle: String {
        var parts: [String] = []
        switch board.kind {
        case .virtual: parts.append("virtual")
        case .serial(let path): parts.append(path.replacingOccurrences(of: "/dev/", with: ""))
        case .wireless(let address): parts.append("wi-fi \(Demo.shownAddress(address))")
        }
        if board.status == .live {
            parts.append(String(format: "%.0f fps · %.1f KB/s", board.link.framesPerSecond, board.link.bytesPerSecond / 1024))
        }
        return parts.joined(separator: " · ")
    }
}

/// Full colour or holo for dropped pictures.
private struct LookPicker: View {
    @Binding var look: String
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 2) {
            ForEach(MediaLook.allCases) { option in
                Button { look = option.rawValue } label: {
                    Text(option == .colour ? "COLOUR" : "HOLO").font(HUDFont.label(10, bold: true)).tracking(0.8)
                        .foregroundStyle(look == option.rawValue ? palette.accent : palette.dim)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(PaintedFrame(name: look == option.rawValue ? "tab-on" : "tab", tone: look == option.rawValue ? .accent : .dim))
                }
                .buttonStyle(.plain)
                .help(option == .colour
                      ? "Full colour. Boards with firmware 0.2 or later get it as JPEG, about 10 KB a picture."
                      : "The theme's five colours, like the media page: sent exactly and even cheaper, and it matches the board's look.")
            }
        }
    }
}

/// What was dropped on a board, with a way to take it off again.
private struct SentRow: View {
    let board: BoardSnapshot
    let sent: SentMedia
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 8) {
            HUDIcon(name: sent.video ? "play" : "camera", tone: sent.error == nil ? .accent : .danger, size: 16)
            VStack(alignment: .leading, spacing: 0) {
                Text(sent.name).font(HUDFont.label(12, bold: true)).foregroundStyle(palette.text).lineLimit(1).truncationMode(.middle)
                Text(detail).font(HUDFont.label(10)).foregroundStyle(sent.error == nil ? palette.dim : palette.danger).lineLimit(2)
            }
            Spacer()
            Chip(text: sent.video ? (sent.playing ? "playing" : "ended") : sent.look == .holo ? "holo" : "colour",
                 tone: sent.error == nil ? .accent : .danger)
            Button(sent.playing ? "Stop" : "Clear") { MediaSender.stop(board.id, model: model) }
                .buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
                .help("Give the canvas page back to drawings")
        }
    }

    private var detail: String {
        if let error = sent.error { return error }
        if sent.video { return "on the canvas page, paced to what the link carries" }
        return "on the canvas page" + (board.link.jpegBytes > 0 && sent.look == .colour ? String(format: " · %.0f KB as JPEG so far", Double(board.link.jpegBytes) / 1024) : "")
    }
}

private struct PendingPortCard: View {
    let board: BoardSnapshot
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette

    var body: some View {
        HUDPanel(title: board.name, tone: .of(board.status), highlighted: true, trailing: board.status.label) {
            if case .serial(let path) = board.kind {
                Fact(key: "Port", value: path, mono: true)
            }
            switch board.status {
            case .failed(let why):
                Text("Cannot open the port: \(why). Glance retries every few seconds. Is another program (a serial monitor, esptool) holding it?")
                    .font(HUDFont.label(12)).foregroundStyle(palette.dim)
            case .connecting:
                Text("Waiting for the board to say who it is. A board without Glance firmware stays here: flash it. So does a board with firmware older than 0.3.2 on a Mac whose USB driver cannot do 921600 baud (the CH340 on many of these boards): flash the preview firmware, which finds a speed that works.")
                    .font(HUDFont.label(12)).foregroundStyle(palette.dim)
                Button("Flash this board") { model.tab = .flash }
                    .buttonStyle(HUDButtonStyle(tone: .warn, compact: true))
            default:
                EmptyView()
            }
        }
    }
}

private struct AddBoardCard: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 12) {
            HUDIcon(name: "usb", tone: .dim, size: 36)
            Text("PLUG IN A BOARD").font(HUDFont.display(13, .heavy)).tracking(1.5).foregroundStyle(palette.dim)
            Text("Boards appear here as soon as they are connected by USB-C. No board? A virtual one behaves exactly like hardware.")
                .font(HUDFont.label(12)).foregroundStyle(palette.dim).multilineTextAlignment(.center)
                .frame(maxWidth: 300)
            Button("Add virtual board") { model.addVirtualBoard() }
                .buttonStyle(HUDButtonStyle())
        }
        .frame(maxWidth: .infinity, minHeight: 250)
        .padding(16)
        .background(PaintedFrame(name: "panel", tone: .dim).opacity(0.6))
    }
}

// MARK: - Inspector

private struct BoardInspector: View {
    let board: BoardSnapshot
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette
    @State private var name = ""
    @State private var brightness = 1.0
    @FocusState private var editingName: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HUDPanel(title: "Board", trailing: board.kind == .virtual ? "virtual" : "usb") {
                TextField("Name", text: $name)
                    .textFieldStyle(.plain)
                    .font(HUDFont.display(16, .heavy))
                    .padding(.vertical, 4)
                    .overlay(alignment: .bottom) { Rectangle().fill(palette.edge).frame(height: 1) }
                    .focused($editingName)
                    .onSubmit { model.engine.rename(board.id, to: name) }
                    .onChange(of: editingName) { if !editingName, name != board.name { model.engine.rename(board.id, to: name) } }
                    .onAppear { name = board.name }
                    .onChange(of: board.id) { name = board.name }
                Fact(key: "Status", value: board.status.label, tone: .of(board.status))
                if case .serial(let path) = board.kind { Fact(key: "Port", value: path, mono: true) }
                Fact(key: "Id", value: board.id, mono: true)
                if let fw = board.firmware {
                    if board.kind != .virtual { Fact(key: "Board", value: fw.board) }
                    Fact(key: "Firmware", value: "\(fw.version) · \(fw.panel) · touch \(fw.touch)")
                }
                if board.status == .live {
                    Fact(key: "Link", value: String(format: "%.0f fps · %.1f KB/s · %d frames", board.link.framesPerSecond,
                                                     board.link.bytesPerSecond / 1024, board.link.framesSent))
                    if board.link.lineRate != 921_600 || board.link.speedFallbacks > 0 || board.link.jpegBytes > 0 {
                        Fact(key: "Line", value: String(format: "%.2f Mbaud · %d fallbacks · %d KB as JPEG", Double(board.link.lineRate) / 1e6,
                                                        board.link.speedFallbacks, board.link.jpegBytes / 1024))
                    }
                    if board.link.timeouts + board.link.receiveErrors + board.link.boardErrors > 0 {
                        Fact(key: "Errors", value: "\(board.link.timeouts) timeouts · \(board.link.receiveErrors) rx · \(board.link.boardErrors) board", tone: .warn)
                    }
                }
                if let light = board.light { Fact(key: "Light", value: "\(light) raw") }
                if board.kind == .virtual {
                    Button("Remove virtual board", role: .destructive) { model.removeBoard(board.id) }
                        .buttonStyle(HUDButtonStyle(tone: .danger, compact: true))
                        .padding(.top, 4)
                }
            }

            HUDPanel(title: "Look") {
                Caption(text: "Theme")
                HStack(spacing: 8) {
                    ThemeKey(label: "Global", themeName: model.config.theme, selected: board.settings.theme == nil) {
                        model.engine.setTheme(board.id, nil)
                    }
                    ForEach(Theme.all, id: \.name) { theme in
                        ThemeKey(label: theme.name, themeName: theme.name, selected: board.settings.theme?.lowercased() == theme.name.lowercased()) {
                            model.engine.setTheme(board.id, theme.name.lowercased())
                        }
                    }
                }
                Caption(text: "Brightness \(Int((brightness * 100).rounded()))%").padding(.top, 4)
                Slider(value: $brightness, in: 0...1) { editing in
                    if !editing { model.engine.setBrightness(board.id, brightness) }
                }
                .onAppear { brightness = board.settings.brightness }
                .onChange(of: board.id) { brightness = board.settings.brightness }
                HUDToggle(label: "Upside down", detail: "Turn the picture 180°", isOn: Binding(
                    get: { board.settings.flipped ?? false }, set: { model.engine.setFlipped(board.id, $0) }))
                HUDToggle(label: "Auto-dim", detail: "Follow the board's light sensor", isOn: Binding(
                    get: { board.settings.autoDim }, set: { model.engine.setAutoDim(board.id, $0) }))
                HUDToggle(label: "Night dim", detail: "Dimmer during the night hours", isOn: Binding(
                    get: { board.settings.nightDim }, set: { model.engine.setNightDim(board.id, $0) }))
            }

            PagesPanel(board: board)
        }
    }
}

private struct ThemeKey: View {
    @Environment(\.palette) private var palette
    let label: String
    let themeName: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        let theme = Palette(theme: GlanceConfig.theme(named: themeName))
        Button(action: action) {
            VStack(spacing: 4) {
                HStack(spacing: 2) {
                    theme.accent.frame(width: 10, height: 10)
                    theme.accent2.frame(width: 10, height: 10)
                    theme.ok.frame(width: 10, height: 10)
                }
                Text(label.uppercased()).font(HUDFont.label(10, bold: true)).tracking(0.8)
                    .foregroundStyle(selected ? theme.accent : palette.dim)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(PaintedFrame(name: selected ? "tab-on" : "tab", tone: selected ? .accent : .dim))
        }
        .buttonStyle(.plain)
    }
}

private struct PagesPanel: View {
    let board: BoardSnapshot
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette

    var body: some View {
        HUDPanel(title: "Pages", trailing: "\(board.pages.count) in order") {
            List {
                ForEach(board.pages) { page in
                    HStack(spacing: 8) {
                        Image(systemName: "line.3.horizontal").foregroundStyle(palette.dim).font(.system(size: 10))
                        StatusDot(tone: page.id == board.page ? .accent : .dim, size: 6)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(page.name).font(HUDFont.label(12, bold: page.id == board.page))
                                .foregroundStyle(page.id == board.page ? palette.accent : palette.text)
                            Text(page.id).font(HUDFont.mono(10)).foregroundStyle(palette.dim)
                        }
                        Spacer()
                        Button { model.engine.showPage(board.id, page: page.id) } label: {
                            Image(systemName: "eye")
                        }
                        .buttonStyle(.borderless)
                        .help("Show this page now")
                        Button { model.removePage(board, page.id) } label: {
                            Image(systemName: "xmark")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove from this board")
                    }
                    .listRowBackground(SwiftUI.Color.clear)
                    .listRowSeparator(.hidden)
                }
                .onMove { from, to in model.movePage(board, from: from, to: to) }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .frame(height: CGFloat(board.pages.count) * 38 + 8)

            HStack {
                Menu {
                    let present = Set(board.pages.map(\.id))
                    let missing = model.pages.filter { !present.contains($0.id) }
                    if missing.isEmpty { Text("Every page is on this board") }
                    ForEach(missing) { page in
                        Button("\(page.name) · \(page.summary)") { model.addPage(board, page.id) }
                    }
                } label: {
                    Text("Add page").font(HUDFont.label(12, bold: true))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Spacer()
                Button("Reset to defaults") { model.engine.resetPages(board.id) }
                    .buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
            }
        }
    }
}
#endif
