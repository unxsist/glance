#if canImport(AppKit) && canImport(SwiftUI)
import AppKit
import Combine
import GlanceCore
import GlanceRuntime
import GlanceScreens
import SwiftUI

/// `deck.json` as the Deck tab edits it. Every change is written at once
/// (atomically, never writable by others) and the boards showing the deck
/// redraw from it; the file stays the source of truth, so hand edits made
/// elsewhere are picked up within two seconds.
@MainActor
final class DeckModel: ObservableObject {
    let file: URL
    let approvals: DeckApprovals
    weak var engine: GlanceEngine?

    @Published private(set) var editor: DeckFileEditor
    /// There is a file (else the built-in deck is shown, and the first edit writes one).
    @Published private(set) var fromFile = false
    @Published private(set) var error: String?
    @Published private(set) var trustProblem: String?
    @Published private(set) var pending: [Pending] = []
    @Published var page = 0
    @Published var slot: Int? = 0
    @Published private(set) var savedAt: Date?

    /// A key that runs code and has not been approved yet.
    struct Pending: Identifiable, Equatable {
        var page: Int
        var slot: Int
        var key: DeckKey
        var id: String { "\(page).\(slot)|\(key.fingerprint)" }
    }

    private var stamp: String?
    private var timer: Timer?

    init(engine: GlanceEngine) {
        self.engine = engine
        let services = DeskServices.shared
        file = services.deckFile ?? GlanceConfig.configDirectory.appendingPathComponent("deck.json")
        approvals = services.approvals
        editor = DeckFileEditor.starting(platform: currentDeskPlatform().name)
        reload(force: true)
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload(force: false) }
        }
    }

    func reload(force: Bool) {
        let attrs = try? FileManager.default.attributesOfItem(atPath: file.path)
        let newStamp = attrs.map { "\(($0[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)/\(($0[.size] as? NSNumber)?.intValue ?? 0)" }
        guard force || newStamp != stamp else { return }
        stamp = newStamp
        if attrs == nil {
            fromFile = false
            error = nil
            trustProblem = nil
            editor = DeckFileEditor.starting(platform: currentDeskPlatform().name)
        } else {
            trustProblem = DeckFileTrust.problem(with: file)
            do {
                editor = try DeckFileEditor(text: String(contentsOf: file, encoding: .utf8))
                fromFile = true
                error = nil
            } catch {
                self.error = "\(error)"
            }
        }
        page = min(page, max(0, editor.pages.count - 1))
        refreshPending()
    }

    private func refreshPending() {
        guard fromFile, let doc = try? DeckParser.parse(Data(editor.text.utf8)) else {
            pending = []
            return
        }
        // The parser splits long pages; map its pages back to the file's by name order.
        var out: [Pending] = []
        for (p, filePage) in editor.pages.enumerated() {
            let parsed = doc.pages.first { $0.name == filePage.name } ?? (p < doc.pages.count ? doc.pages[p] : nil)
            for (i, key) in (parsed?.keys ?? []).enumerated() {
                if let key, key.needsApproval, !approvals.isApproved(key) { out.append(Pending(page: p, slot: i, key: key)) }
            }
        }
        pending = out
    }

    var currentPage: DeckFileEditor.Page? { page < editor.pages.count ? editor.pages[page] : nil }

    var selected: DeckKeyDraft? {
        guard let slot, let p = currentPage, slot < p.keys.count else { return nil }
        return p.keys[slot]
    }

    func isPending(page: Int, slot: Int) -> Bool { pending.contains { $0.page == page && $0.slot == slot } }

    // MARK: Edits

    func update(_ draft: DeckKeyDraft) {
        guard let slot else { return }
        editor.set(page: page, slot: slot, draft)
        save()
    }

    func clearSelected() {
        guard let slot else { return }
        editor.clear(page: page, slot: slot)
        save()
    }

    func move(by delta: Int) {
        guard let slot, let p = currentPage else { return }
        let to = slot + delta
        guard to >= 0, to < p.keys.count else { return }
        editor.swap(page: page, slot, to)
        self.slot = to
        save()
    }

    func addPage() {
        page = editor.addPage(name: "Page \(editor.pages.count + 1)")
        slot = 0
        save()
    }

    func approve(_ item: Pending) {
        approvals.approve(item.key)
        refreshPending()
        engine?.redrawBoards(showing: "deck")
    }

    private func save() {
        do {
            try DeckFileEditor.write(editor.text, to: file)
            fromFile = true
            error = nil
            savedAt = Date()
            let attrs = try? FileManager.default.attributesOfItem(atPath: file.path)
            stamp = attrs.map { "\(($0[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)/\(($0[.size] as? NSNumber)?.intValue ?? 0)" }
            trustProblem = DeckFileTrust.problem(with: file)
            DeckScreen.fileChanged()
            engine?.redrawBoards(showing: "deck")
        } catch {
            self.error = "Could not save: \(error)"
        }
        refreshPending()
    }

    func openFile() {
        if !FileManager.default.fileExists(atPath: file.path) { save() }
        NSWorkspace.shared.open(file)
    }
}

struct DeckTab: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        DeckTabBody(deck: model.deck)
    }
}

private struct DeckTabBody: View {
    @ObservedObject var deck: DeckModel
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    KeyGridPanel(deck: deck)
                    ApprovalsPanel(deck: deck)
                }
                .padding(.leading, 22)
                .padding(.vertical, 12)
            }
            .scrollIndicators(.hidden)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    DeckPreviewPanel(deck: deck)
                    KeyInspector(deck: deck)
                }
                .padding(.trailing, 22)
                .padding(.vertical, 12)
            }
            .scrollIndicators(.hidden)
            .frame(width: 400)
        }
    }
}

// MARK: - The grid

private struct KeyGridPanel: View {
    @ObservedObject var deck: DeckModel
    @Environment(\.palette) private var palette

    var body: some View {
        HUDPanel(title: "Keys", trailing: deck.fromFile ? "deck.json" : "built-in deck") {
            HStack(spacing: 8) {
                ForEach(Array(deck.editor.pages.enumerated()), id: \.offset) { i, page in
                    Button(page.name.uppercased()) {
                        deck.page = i
                        deck.slot = 0
                    }
                    .buttonStyle(HUDButtonStyle(tone: deck.page == i ? .accent : .dim, compact: true))
                }
                Button("+ Page") { deck.addPage() }.buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
                Spacer()
                if let saved = deck.savedAt {
                    Chip(text: "Saved \(saved.formatted(date: .omitted, time: .standard))", tone: .ok)
                }
            }
            if let page = deck.currentPage {
                let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: page.columns)
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(0..<page.keys.count, id: \.self) { slot in
                        KeyCap(key: page.keys[slot], selected: deck.slot == slot, pending: deck.isPending(page: deck.page, slot: slot))
                            .onTapGesture { deck.slot = slot }
                    }
                }
                .padding(.vertical, 4)
                if page.overflow > 0 {
                    Text("\(page.overflow) more key\(page.overflow == 1 ? "" : "s") after these; the board shows them on another page. Edit those in the file.")
                        .font(HUDFont.label(11)).foregroundStyle(palette.dim)
                }
            }
            if !deck.fromFile {
                Text("This is the built-in deck. Your first change writes it to deck.json, which then is yours to change here or by hand.")
                    .font(HUDFont.label(12)).foregroundStyle(palette.dim)
            }
            if let error = deck.error {
                Text(error).font(HUDFont.mono(11)).foregroundStyle(palette.danger)
            }
            if let trust = deck.trustProblem {
                HStack(spacing: 8) {
                    Chip(text: "Locked", tone: .danger)
                    Text("Keys that run code do nothing: \(trust).").font(HUDFont.label(12)).foregroundStyle(palette.danger)
                }
            }
            HStack(spacing: 8) {
                Text(deck.file.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).font(HUDFont.mono(11)).foregroundStyle(palette.dim)
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Open the file") { deck.openFile() }.buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
                    .help("For state, hold actions, confirm, steps and HTTP headers: docs/deck.md has every field")
            }
        }
    }
}

/// A key as the deck draws it: the painted key plate in the key's tone.
private struct KeyCap: View {
    let key: DeckKeyDraft?
    let selected: Bool
    let pending: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        let tone = key.map { HUD.Tone.named($0.tone) } ?? .dim
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 6) {
                if let key {
                    HUDIcon(name: key.icon ?? "more", tone: tone, size: 28)
                        .opacity(key.icon == nil ? 0.35 : 1)
                    Text((key.label.isEmpty ? "—" : key.label).uppercased())
                        .font(HUDFont.label(12, bold: true)).tracking(0.8).lineLimit(1)
                        .foregroundStyle(palette.tone(tone))
                    Text(kindLabel(key)).font(HUDFont.mono(10)).foregroundStyle(palette.dim).lineLimit(1)
                } else {
                    Text("EMPTY").font(HUDFont.label(10, bold: true)).foregroundStyle(palette.dim.opacity(0.6))
                }
            }
            .frame(maxWidth: .infinity, minHeight: 92)
            .padding(.horizontal, 6)
            .background(PaintedFrame(name: selected ? "key-lit" : "key", tone: key == nil ? .dim : tone, scale: 0.7)
                .opacity(key == nil && !selected ? 0.45 : 1))
            if pending { Chip(text: "New", tone: .warn).padding(6) }
        }
        .contentShape(Rectangle())
    }

    private func kindLabel(_ key: DeckKeyDraft) -> String {
        guard let kind = key.kind else { return key.extras.contains("state") ? "state only" : "no action" }
        let value = key.value.isEmpty ? "" : " " + key.value
        return (DeckActionKind(rawValue: kind)?.short ?? kind) + value
    }
}

// MARK: - Preview on a board

private struct DeckPreviewPanel: View {
    @ObservedObject var deck: DeckModel
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette

    var body: some View {
        let board = previewBoard
        HUDPanel(title: "On the board", trailing: board?.name) {
            if let board {
                BoardMirror(boardID: board.id, feed: model.feed(board.id))
                    .shadow(color: .black.opacity(0.5), radius: 10, y: 6)
                Text("This is the deck page on \(board.name), live. Changes show here as you make them; click a key to press it.")
                    .font(HUDFont.label(11)).foregroundStyle(palette.dim)
            } else {
                Text("No board shows the deck page. Add Deck to a board under Boards > Pages.").font(HUDFont.label(12)).foregroundStyle(palette.dim)
            }
        }
        .onAppear {
            if let board, board.page != "deck" { model.engine.showPage(board.id, page: "deck") }
        }
    }

    private var previewBoard: BoardSnapshot? {
        model.liveBoards.first { $0.page == "deck" } ?? model.liveBoards.first { $0.pages.contains { $0.id == "deck" } }
    }
}

// MARK: - The inspector

enum DeckActionKind: String, CaseIterable, Identifiable {
    case run, open, app, keys, text, media, page, deck, launch, http
    var id: String { rawValue }

    var short: String {
        switch self {
        case .text: return "type"
        case .launch: return "agent"
        default: return rawValue
        }
    }

    var title: String {
        switch self {
        case .run: return "Run a command"
        case .open: return "Open a URL, file or folder"
        case .app: return "Start an app"
        case .keys: return "Press a key chord"
        case .text: return "Type text"
        case .media: return "Media or volume"
        case .page: return "Show a Glance page"
        case .deck: return "Show a deck page"
        case .launch: return "Launch an agent preset"
        case .http: return "Call a URL (webhook)"
        }
    }

    var prompt: String {
        switch self {
        case .run: return "make -j8"
        case .open: return "https://github.com/pulls or ~/Downloads"
        case .app: return "Spotify, Visual Studio Code, terminal, browser"
        case .keys: return "cmd+shift+4"
        case .text: return "Text typed into the focused window"
        case .media: return ""
        case .page: return ""
        case .deck: return "2, or a page name"
        case .launch: return "a preset name from presets.json"
        case .http: return "http://homeassistant.local:8123/api/…"
        }
    }

    /// Runs code or types: asks once before it runs (docs/deck.md, Trust).
    var asksFirst: Bool { [.run, .app, .keys, .text, .http].contains(self) }
}

private struct KeyInspector: View {
    @ObservedObject var deck: DeckModel
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette
    @State private var draft = DeckKeyDraft(label: "")
    @State private var exists = false
    @State private var choosingIcon = false

    var body: some View {
        HUDPanel(title: exists ? "Key" : "Empty slot", trailing: deck.slot.map { "slot \($0 + 1)" }) {
            if deck.slot == nil {
                Text("Pick a key on the left.").font(HUDFont.label(12)).foregroundStyle(palette.dim)
            } else {
                HStack(spacing: 10) {
                    Button { choosingIcon = true } label: {
                        HUDIcon(name: draft.icon ?? "more", tone: HUD.Tone.named(draft.tone), size: 30)
                            .padding(8)
                            .background(PaintedFrame(name: "key", tone: HUD.Tone.named(draft.tone), scale: 0.5))
                    }
                    .buttonStyle(.plain)
                    .help("Choose the icon")
                    .popover(isPresented: $choosingIcon) { IconChooser(selected: draft.icon) { draft.icon = $0; commit(); choosingIcon = false } }
                    TextField("Label", text: $draft.label)
                        .textFieldStyle(.plain)
                        .font(HUDFont.display(16, .heavy))
                        .padding(.vertical, 4)
                        .overlay(alignment: .bottom) { Rectangle().fill(palette.edge).frame(height: 1) }
                        .onSubmit(commit)
                }
                Caption(text: "Tone")
                HStack(spacing: 6) {
                    ForEach(DeckFileEditor.tones, id: \.self) { tone in
                        Button { draft.tone = tone; commit() } label: {
                            Circle().fill(palette.tone(HUD.Tone.named(tone))).frame(width: 16, height: 16)
                                .padding(5)
                                .background(PaintedFrame(name: HUD.Tone.named(draft.tone) == HUD.Tone.named(tone) ? "tab-on" : "tab", tone: HUD.Tone.named(tone)))
                        }
                        .buttonStyle(.plain)
                        .help(tone)
                    }
                }
                Caption(text: "When tapped").padding(.top, 2)
                if draft.editable {
                    actionEditor
                } else {
                    Text("This key does more than this editor writes (\(draft.kind ?? "?")). Open the file to change its action; label, icon and tone can be changed here.")
                        .font(HUDFont.label(12)).foregroundStyle(palette.warn)
                    CodeBlock(text: draft.key.fingerprint)
                }
                if !draft.extras.isEmpty {
                    Text("Also has \(draft.extras.joined(separator: ", ")), kept as written in the file.")
                        .font(HUDFont.label(11)).foregroundStyle(palette.dim)
                }
                HStack(spacing: 8) {
                    Button("◀") { deck.move(by: -1) }.buttonStyle(HUDButtonStyle(tone: .dim, compact: true)).help("Move left")
                    Button("▶") { deck.move(by: 1) }.buttonStyle(HUDButtonStyle(tone: .dim, compact: true)).help("Move right")
                    Spacer()
                    if exists {
                        Button("Remove key") { deck.clearSelected() }.buttonStyle(HUDButtonStyle(tone: .danger, compact: true))
                    } else {
                        Button("Add key") { if draft.label.isEmpty { draft.label = "New" }; commit() }.buttonStyle(HUDButtonStyle(compact: true))
                    }
                }
            }
        }
        .onAppear(perform: load)
        .onChange(of: deck.slot) { load() }
        .onChange(of: deck.page) { load() }
        .onChange(of: deck.editor) { if deck.selected != draft { load() } }
    }

    @ViewBuilder private var actionEditor: some View {
        let kind = draft.kind.flatMap(DeckActionKind.init(rawValue:))
        Menu {
            Button("Nothing") { draft.kind = nil; draft.value = ""; commit() }
            ForEach(DeckActionKind.allCases) { k in
                Button(k.title) { draft.kind = k.rawValue; draft.value = defaultValue(k); commit() }
            }
        } label: {
            Text((kind?.title ?? "Nothing").uppercased()).font(HUDFont.label(12, bold: true))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        switch kind {
        case .media?:
            Picker("", selection: Binding(get: { draft.value }, set: { draft.value = $0; commit() })) {
                ForEach(MediaKey.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
            }
            .labelsHidden()
        case .page?:
            Picker("", selection: Binding(get: { draft.value }, set: { draft.value = $0; commit() })) {
                ForEach(model.pages) { Text($0.name).tag($0.id) }
            }
            .labelsHidden()
        case let k?:
            TextField(k.prompt, text: $draft.value)
                .textFieldStyle(.roundedBorder)
                .font(HUDFont.mono(12))
                .onSubmit(commit)
        case nil:
            Text("The key shows a label and lights from its state, if it has one.").font(HUDFont.label(11)).foregroundStyle(palette.dim)
        }
        if let k = kind, k.asksFirst || (k == .open && !draft.value.lowercased().hasPrefix("http")) {
            HStack(alignment: .top, spacing: 6) {
                HUDIcon(name: "lock", tone: .warn, size: 14)
                Text("Runs on your Mac as you: the board asks once before the first run, and again whenever this changes. Approve it below or on the board.")
                    .font(HUDFont.label(11)).foregroundStyle(palette.warn)
            }
        }
        if kind != nil {
            Button("Save") { commit() }.buttonStyle(HUDButtonStyle(compact: true)).keyboardShortcut(.return, modifiers: .command)
        }
    }

    private func defaultValue(_ k: DeckActionKind) -> String {
        switch k {
        case .media: return MediaKey.playPause.rawValue
        case .page: return "clock"
        default: return ""
        }
    }

    private func load() {
        if let key = deck.selected {
            draft = key
            exists = true
        } else {
            draft = DeckKeyDraft(label: "")
            exists = false
        }
    }

    private func commit() {
        guard exists || !draft.label.isEmpty || draft.kind != nil || draft.icon != nil else { return }
        deck.update(draft)
        exists = true
    }
}

private struct IconChooser: View {
    let selected: String?
    let choose: (String) -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(40), spacing: 4), count: 8), spacing: 4) {
                ForEach(HUD.iconNames, id: \.self) { name in
                    Button { choose(name) } label: {
                        HUDIcon(name: name, tone: name == selected ? .accent : .dim, size: 24)
                            .frame(width: 40, height: 40)
                            .background(PaintedFrame(name: name == selected ? "tab-on" : "tab", tone: .dim).opacity(name == selected ? 1 : 0.4))
                    }
                    .buttonStyle(.plain)
                    .help(name)
                }
            }
            .padding(12)
        }
        .frame(width: 370, height: 320)
        .background(palette.background)
    }
}

// MARK: - Approvals

private struct ApprovalsPanel: View {
    @ObservedObject var deck: DeckModel
    @Environment(\.palette) private var palette

    var body: some View {
        HUDPanel(title: "Waiting for your approval", tone: deck.pending.isEmpty ? .ok : .warn, highlighted: !deck.pending.isEmpty,
                 trailing: deck.pending.isEmpty ? "all approved" : "\(deck.pending.count) key\(deck.pending.count == 1 ? "" : "s")") {
            Text("Keys from deck.json that run commands, call URLs, start apps or type ask once before they run. The approval covers exactly what is shown: change the command and the key asks again. Approvals are kept outside the config folder, so whatever can edit deck.json cannot approve its own keys.")
                .font(HUDFont.label(11)).foregroundStyle(palette.dim)
            if deck.pending.isEmpty {
                Text(deck.fromFile ? "Every key that runs code has been approved." : "The built-in deck is part of Glance and needs no approval.")
                    .font(HUDFont.label(12)).foregroundStyle(palette.ok)
            }
            ForEach(deck.pending) { item in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        HUDIcon(name: item.key.icon ?? "more", tone: .warn, size: 20)
                        Text(item.key.label.uppercased()).font(HUDFont.label(13, bold: true))
                        Chip(text: "New", tone: .warn)
                        Spacer()
                        Button("Show") { deck.page = item.page; deck.slot = item.slot }
                            .buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
                        Button("Allow") { deck.approve(item) }
                            .buttonStyle(HUDButtonStyle(tone: .warn, compact: true))
                            .disabled(deck.trustProblem != nil)
                    }
                    CodeBlock(text: item.key.fingerprint)
                }
                .padding(.vertical, 2)
            }
        }
    }
}

extension HUD.Tone {
    /// The deck file's tone names.
    static func named(_ name: String?) -> HUD.Tone {
        switch name {
        case "accent2": return .accent2
        case "ok": return .ok
        case "warn": return .warn
        case "danger": return .danger
        case "dim": return .dim
        default: return .accent
        }
    }
}
#endif
