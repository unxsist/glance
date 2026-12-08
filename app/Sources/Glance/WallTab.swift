#if canImport(AppKit) && canImport(SwiftUI)
import AppKit
import GlanceCore
import GlanceRuntime
import SwiftUI

/// Several boards as one installation: where each sits, how far apart,
/// which wall page they show. The picture is the engine's own wall render
/// (every board's frame in its painted bezel, turned boards turned), so it
/// is exactly what the boards are told to draw.
struct WallTab: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let wall = model.wall {
                    WallPicturePanel(wall: wall)
                    HStack(alignment: .top, spacing: 18) {
                        WallPagesPanel(wall: wall)
                        WallBoardsPanel(wall: wall)
                            .frame(width: 380)
                    }
                } else {
                    NoWallPanel()
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
        }
        .scrollIndicators(.hidden)
    }
}

/// The live picture of the wall, refreshed a few times a second while shown.
final class WallFeed: ObservableObject {
    @Published private(set) var image: CGImage?
    private var timer: Timer?
    private var busy = false

    func start(_ engine: GlanceEngine) {
        guard timer == nil else { return }
        tick(engine)
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick(engine) }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick(_ engine: GlanceEngine) {
        guard !busy else { return }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let picture = engine.wallPicture(scale: 1, bezels: true)?.cgImage(opaque: false)
            DispatchQueue.main.async {
                self?.busy = false
                self?.image = picture
            }
        }
    }
}

private struct WallPicturePanel: View {
    let wall: WallSnapshot
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette
    @StateObject private var feed = WallFeed()
    @State private var spacing = 0.0
    @State private var spacingY = 0.0

    var body: some View {
        HUDPanel(title: "Wall", highlighted: arranging, trailing: trailing) {
            if arranging { ArrangeBanner(wall: wall) }
            ZStack {
                if let image = feed.image {
                    GeometryReader { proxy in
                        let k = proxy.size.width / CGFloat(max(1, wall.width))
                        ZStack(alignment: .topLeading) {
                            Image(decorative: image, scale: 1).resizable().interpolation(.medium)
                            ForEach(wall.boards, id: \.id) { board in
                                BoardHotspot(board: board, scale: k, selected: model.selectedBoard == board.id)
                            }
                        }
                    }
                    .aspectRatio(CGFloat(wall.width) / CGFloat(max(1, wall.height)), contentMode: .fit)
                } else {
                    SwiftUI.Color.clear.frame(height: 220)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .shadow(color: .black.opacity(0.55), radius: 14, y: 8)

            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Caption(text: wall.rows > 1 ? "Spacing across \(format(spacing)) mm" : "Spacing \(format(spacing)) mm")
                    Slider(value: $spacing, in: -5...20, step: 0.5) { editing in
                        if !editing { model.engine.updateWall { [spacing] in $0.spacingX = spacing } }
                    }
                    .frame(maxWidth: 320)
                }
                if wall.rows > 1 {
                    VStack(alignment: .leading, spacing: 2) {
                        Caption(text: "Down \(format(spacingY)) mm")
                        Slider(value: $spacingY, in: -5...20, step: 0.5) { editing in
                            if !editing { model.engine.updateWall { [spacingY] in $0.spacingY = spacingY } }
                        }
                        .frame(maxWidth: 220)
                    }
                }
                Button("Test card") { model.engine.showWallPage("wall-align") }
                    .buttonStyle(HUDButtonStyle(tone: wall.page == "wall-align" ? .accent : .dim, compact: true))
                    .help("Diagonal lines across every board: move the slider until they run straight across the bezels")
                Spacer()
                Button("Identify") { model.engine.identifyBoards() }
                    .buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
                    .help("Every board shows its name and place for a few seconds")
                if arranging {
                    Button("Cancel") { model.engine.cancelArranging() }
                        .buttonStyle(HUDButtonStyle(tone: .warn, compact: true))
                } else {
                    Button("Arrange by tapping") { model.engine.arrangeWall(boards: wall.boards.map(\.id), columns: wall.rows > 1 ? wall.columns : nil) }
                        .buttonStyle(HUDButtonStyle(compact: true))
                        .help("Every board shows TAP: tap them left to right, top row first")
                }
            }
            Text("The spacing is the gap between the boards' edges in millimetres (0 is touching). Show the test card and move the slider until its lines run straight from one board to the next.")
                .font(HUDFont.label(11)).foregroundStyle(palette.dim)
        }
        .onAppear {
            spacing = wall.settings.spacingX
            spacingY = wall.settings.spacingY
            feed.start(model.engine)
        }
        .onDisappear { feed.stop() }
        .onChange(of: wall.settings.spacingX) { spacing = wall.settings.spacingX }
        .onChange(of: wall.settings.spacingY) { spacingY = wall.settings.spacingY }
    }

    private var arranging: Bool { wall.mode == "arranging" }

    private var trailing: String {
        var parts = ["\(wall.boards.count) boards", "\(wall.columns) x \(wall.rows)"]
        if wall.mode == "span", wall.sync.framesPerSecond > 0 {
            parts.append(String(format: "%.0f wall fps · %.0f ms apart", wall.sync.framesPerSecond, wall.sync.skewMedian))
        }
        return parts.joined(separator: " · ")
    }

    private func format(_ v: Double) -> String { v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.1f", v) }
}

/// A click target over one board of the wall picture.
private struct BoardHotspot: View {
    let board: WallSnapshot.Board
    let scale: CGFloat
    let selected: Bool
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette

    var body: some View {
        let r = board.rect
        ZStack(alignment: .bottomLeading) {
            Rectangle()
                .strokeBorder(selected ? palette.accent : SwiftUI.Color.clear, lineWidth: 2)
                .contentShape(Rectangle())
            HStack(spacing: 4) {
                Text(board.name.uppercased()).font(HUDFont.label(10, bold: true)).tracking(0.8)
                if board.flipped { Text("↻").font(HUDFont.label(10, bold: true)) }
                if board.pinned { Text("PINNED").font(HUDFont.label(9, bold: true)).foregroundStyle(palette.warn) }
            }
            .foregroundStyle(palette.text)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(SwiftUI.Color.black.opacity(0.65))
            .offset(y: 22)
        }
        .frame(width: CGFloat(r.w) * scale, height: CGFloat(r.h) * scale)
        .offset(x: CGFloat(r.x) * scale, y: CGFloat(r.y) * scale)
        .onTapGesture { model.selectedBoard = board.id }
        .help("\(board.name): \(board.role)\(board.page.map { " · \($0)" } ?? "")")
    }
}

private struct ArrangeBanner: View {
    let wall: WallSnapshot
    @Environment(\.palette) private var palette

    var body: some View {
        let tapped = wall.arrangeOrder?.count ?? 0
        let total = wall.arrangeBoards?.count ?? wall.boards.count
        HStack(spacing: 10) {
            HUDIcon(name: "needs-you", tone: .warn, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text("TAP THE BOARDS LEFT TO RIGHT").font(HUDFont.display(13, .heavy)).tracking(1.2).foregroundStyle(palette.warn)
                Text("Top row first. Each board shows TAP until it is tapped, then its place. \(tapped) of \(total) done.")
                    .font(HUDFont.label(11)).foregroundStyle(palette.dim)
            }
        }
    }
}

private struct WallPagesPanel: View {
    let wall: WallSnapshot
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette

    var body: some View {
        let all = model.engine.wallPages
        let names = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        HUDPanel(title: "Wall pages", trailing: wall.mode == "split" ? "each board its own" : "spanning the wall") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                ForEach(wall.settings.pageIDs, id: \.self) { id in
                    let on = wall.page == id
                    Button { model.engine.showWallPage(id) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                HUDIcon(name: icon(id), tone: on ? .accent : .dim, size: 18)
                                Spacer()
                                if on { Chip(text: "showing", tone: .accent) }
                            }
                            Text((names[id]?.name ?? id).uppercased()).font(HUDFont.display(12, .heavy)).tracking(1)
                                .foregroundStyle(on ? palette.accent : palette.text).lineLimit(1)
                            Text(names[id]?.summary ?? "").font(HUDFont.label(10)).foregroundStyle(palette.dim).lineLimit(2)
                                .frame(maxWidth: .infinity, minHeight: 26, alignment: .topLeading)
                        }
                        .padding(10)
                        .background(PaintedFrame(name: on ? "key-lit" : "key", tone: on ? .accent : .dim))
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack {
                Menu {
                    let present = Set(wall.settings.pageIDs)
                    let missing = all.filter { !present.contains($0.id) && $0.id != "wall-align" }
                    if missing.isEmpty { Text("Every wall page is in the list") }
                    ForEach(missing) { page in
                        Button("\(page.name) · \(page.summary)") {
                            model.engine.updateWall { $0.pages = $0.pageIDs + [page.id] }
                        }
                    }
                    if wall.settings.pageIDs.count > 1 {
                        Divider()
                        ForEach(wall.settings.pageIDs.filter { $0 != WallSettings.split }, id: \.self) { id in
                            Button("Remove \(names[id]?.name ?? id)") {
                                model.engine.updateWall { $0.pages = $0.pageIDs.filter { $0 != id } }
                            }
                        }
                    }
                } label: {
                    Text("Pages…").font(HUDFont.label(12, bold: true))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Spacer()
                Text("Swiping any board of the wall goes to the next page for all of them.")
                    .font(HUDFont.label(11)).foregroundStyle(palette.dim)
            }
        }
    }

    private func icon(_ id: String) -> String {
        switch id {
        case WallSettings.split: return "monitor"
        case "wall-clock": return "clock"
        case "wall-pulse": return "agent"
        case "wall-matrix": return "code"
        case "wall-media", "wall-video": return "camera"
        case "wall-align": return "settings"
        default: return "sparkle"
        }
    }
}

private struct WallBoardsPanel: View {
    let wall: WallSnapshot
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HUDPanel(title: "Boards", trailing: "left to right") {
                ForEach(wall.boards, id: \.id) { board in
                    HStack(spacing: 8) {
                        StatusDot(tone: .of(board.status))
                        VStack(alignment: .leading, spacing: 0) {
                            Text(board.name).font(HUDFont.label(12, bold: true))
                                .foregroundStyle(model.selectedBoard == board.id ? palette.accent : palette.text)
                            Text("row \(board.row + 1), place \(board.column + 1) · \(board.role)")
                                .font(HUDFont.label(10)).foregroundStyle(palette.dim)
                        }
                        Spacer()
                        Button(board.flipped ? "Turned" : "Upright") { model.engine.setFlipped(board.id, !board.flipped) }
                            .buttonStyle(HUDButtonStyle(tone: board.flipped ? .accent : .dim, compact: true))
                            .help("Mounted upside down (USB on the other side)")
                        Button(board.pinned ? "Pinned" : "Pin") {
                            let id = board.id
                            model.engine.updateWall { s in
                                if s.pinned.contains(id) { s.pinned.removeAll { $0 == id } } else { s.pinned.append(id) }
                            }
                        }
                        .buttonStyle(HUDButtonStyle(tone: board.pinned ? .warn : .dim, compact: true))
                        .help("A pinned board keeps its own pages; wall pages flow around it")
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { model.selectedBoard = board.id }
                }
            }
            HUDPanel(title: "Together") {
                HUDToggle(label: "Session detail next door", detail: "Tapping a session opens it on the neighbouring board",
                          isOn: binding(\.companion))
                HUDToggle(label: "Requests on a free board", detail: "A permission request or question takes a board of its own",
                          isOn: binding(\.prompts))
                HUDToggle(label: "Sweep when an agent waits", detail: "One alert across the whole wall", isOn: binding(\.alert))
                Button("Take the wall apart", role: .destructive) { model.engine.setWall(nil) }
                    .buttonStyle(HUDButtonStyle(tone: .danger, compact: true))
                    .padding(.top, 4)
            }
        }
    }

    private func binding(_ key: WritableKeyPath<WallSettings, Bool>) -> Binding<Bool> {
        Binding(get: { wall.settings[keyPath: key] }, set: { v in model.engine.updateWall { $0[keyPath: key] = v } })
    }
}

/// No wall yet: pick boards and how they hang.
private struct NoWallPanel: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette
    @State private var chosen: Set<String> = []
    @State private var columns = 0

    var body: some View {
        let live = model.boards.filter { $0.identified }
        HUDPanel(title: "Make a wall", trailing: "\(live.count) boards") {
            Text("Hang two or more boards next to each other and they become one screen: a clock across all of them, the agents' pulse, a picture split over the bezels. Choose the boards, then tap them in order on the boards themselves.")
                .font(HUDFont.label(12)).foregroundStyle(palette.dim)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 14)], spacing: 14) {
                ForEach(live) { board in
                    let on = chosen.contains(board.id)
                    Button {
                        if on { chosen.remove(board.id) } else { chosen.insert(board.id) }
                    } label: {
                        VStack(spacing: 6) {
                            BoardMirror(boardID: board.id, feed: model.feed(board.id), dimmed: !on, interactive: false)
                            HStack {
                                StatusDot(tone: on ? .accent : .dim)
                                Text(board.name.uppercased()).font(HUDFont.label(11, bold: true)).foregroundStyle(on ? palette.accent : palette.dim)
                                Spacer()
                            }
                        }
                        .padding(8)
                        .background(PaintedFrame(name: on ? "panel-hi" : "panel", tone: on ? .accent : .dim))
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack(spacing: 10) {
                Caption(text: "Rows")
                ForEach([0, 2, 3], id: \.self) { c in
                    Button(c == 0 ? "One row" : "\(c) per row") { columns = c }
                        .buttonStyle(HUDButtonStyle(tone: columns == c ? .accent : .dim, compact: true))
                }
                Spacer()
                Button("Arrange by tapping") {
                    model.engine.arrangeWall(boards: order(live), columns: columns == 0 ? nil : columns)
                }
                .buttonStyle(HUDButtonStyle(compact: true))
                .disabled(chosen.count < 2)
                Button("Use this order") {
                    let ids = order(live)
                    let c = columns == 0 ? ids.count : columns
                    let rows = stride(from: 0, to: ids.count, by: c).map { Array(ids[$0..<min(ids.count, $0 + c)]).map { Optional($0) } }
                    model.engine.setWall(WallSettings(rows: rows))
                }
                .buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
                .disabled(chosen.count < 2)
                .help("Hang them in the order shown here, without tapping")
            }
        }
        .onAppear { if chosen.isEmpty { chosen = Set(live.filter { $0.status == .live }.map(\.id)) } }
    }

    private func order(_ live: [BoardSnapshot]) -> [String] { live.map(\.id).filter(chosen.contains) }
}
#endif
