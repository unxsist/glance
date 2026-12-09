#if canImport(AppKit) && canImport(SwiftUI)
import AppKit
import GlanceCore
import GlanceProtocol
import GlanceRuntime
import GlanceSerial
import SwiftUI

/// One flash run as the tab shows it.
@MainActor
final class FlashSession: ObservableObject {
    static let shared = FlashSession()

    enum Phase: Equatable {
        case idle
        case running
        case done(String)
        case failed(String)
        case cancelled
    }

    @Published var phase: Phase = .idle
    @Published var port: String?
    @Published var stage = ""
    @Published var fraction = 0.0
    @Published var log: [String] = []
    private var job: FlashJob?
    private var started = Date()

    func start(engine: GlanceEngine, port: String, image: URL) {
        self.port = port
        phase = .running
        stage = "connecting"
        fraction = 0
        log = ["Flashing \(image.lastPathComponent) to \(port)"]
        started = Date()
        job = engine.flash(port: port, image: image, callbackQueue: .main, progress: { [weak self] p in
            MainActor.assumeIsolated {
                self?.stage = p.stage.rawValue
                self?.fraction = p.fraction
            }
        }, log: { [weak self] line in
            MainActor.assumeIsolated { self?.append(line) }
        }, completion: { [weak self] result in
            MainActor.assumeIsolated {
                guard let self else { return }
                let seconds = String(format: "%.0f s", Date().timeIntervalSince(self.started))
                switch result {
                case .success(let chip):
                    self.phase = .done("\(chip.description), \(seconds)")
                    self.append("Done in \(seconds). The board restarts into Glance.")
                case .failure(let error):
                    if case FlashError.cancelled = error {
                        self.phase = .cancelled
                        self.append("Cancelled. The board waits in its bootloader until flashed again or reset.")
                    } else {
                        self.phase = .failed("\(error)")
                        self.append("Failed: \(error)")
                    }
                }
                self.job = nil
            }
        })
    }

    func cancel() { job?.cancel() }

    private func append(_ line: String) {
        let t = String(format: "%5.1f", Date().timeIntervalSince(started))
        log.append("\(t)  \(line)")
        if log.count > 600 { log.removeFirst(log.count - 600) }
    }
}

struct FlashTab: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette
    @ObservedObject private var session = FlashSession.shared
    @State private var selected: String?
    @State private var confirming = false
    /// The channels this build has; one (stable) as published now.
    private let channels = AppPaths.firmwareChannels
    /// Whether there is a firmware choice to make at all.
    private var choosing: Bool { channels.count > 1 }
    /// The channel picked, or the only one there is.
    private var channel: AppPaths.FirmwareChannel {
        channels.contains(model.flashChannel) ? model.flashChannel : (channels.first ?? .stable)
    }
    /// What the board on the chosen port said it is, when it runs Glance.
    private var reported: BoardModel? { selected.flatMap { FirmwareImages.reportedBoard(onPort: $0, in: model.boards) } }
    /// The board picked, else the one that answered, else the 2.4".
    private var board: BoardModel { FirmwareImages.board(requested: model.flashBoard, reported: reported) ?? .esp32_2432S024 }

    var body: some View {
        let image = AppPaths.firmware(channel, board: board)
        let version = AppPaths.firmwareVersion(channel, board: board)
        HStack(alignment: .top, spacing: 18) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HUDPanel(title: "1 · Pick the port", trailing: "\(model.ports.count) found") {
                        if model.ports.isEmpty {
                            Text("No serial ports. Plug the board in with a USB cable that carries data (charge-only cables show nothing). The CYD's CH340 appears as /dev/cu.usbserial-… or /dev/cu.wchusbserial….")
                                .font(HUDFont.label(12)).foregroundStyle(palette.dim)
                        }
                        ForEach(model.ports) { port in
                            PortRow(port: port, selected: selected == port.path, board: boardName(port.path)) { selected = port.path }
                        }
                    }
                    BoardPanel(choice: $model.flashBoard, board: board, reported: reported, channel: channel)
                    if choosing {
                        ChannelPanel(channel: $model.flashChannel, channels: channels, board: board)
                    }
                    HUDPanel(title: choosing ? "4 · Flash" : "3 · Flash", tone: channel == .preview ? .warn : .accent) {
                        if let image {
                            Fact(key: "Board", value: board.displayName)
                            Fact(key: "Firmware", value: choosing ? "\(channel == .stable ? "Stable" : "Preview") \(version ?? "")" : (version ?? ""),
                                 tone: channel == .preview ? .warn : nil)
                            Fact(key: "Image", value: image.lastPathComponent, mono: true)
                            Fact(key: "Size", value: fileSize(image))
                            Fact(key: "Offset", value: "0x0 (bootloader, partitions and app)", mono: true)
                        } else {
                            Text(choosing ? "This build has no \(channel.rawValue) firmware for the \(board.displayName)."
                                          : "This build has no firmware for the \(board.displayName).").foregroundStyle(palette.danger)
                        }
                        if let warning = FirmwareImages.mismatchWarning(chosen: board, reported: reported) {
                            Text(warning).font(HUDFont.label(11)).foregroundStyle(palette.warn)
                        }
                        HStack(spacing: 10) {
                            Button(channel == .stable ? "Flash Glance firmware" : "Flash preview firmware") { confirming = true }
                                .buttonStyle(HUDButtonStyle(tone: .warn))
                                .disabled(selected == nil || image == nil || session.phase == .running)
                            if session.phase == .running {
                                Button("Cancel") { session.cancel() }.buttonStyle(HUDButtonStyle(tone: .danger, compact: true))
                            }
                        }
                        .confirmationDialog("Flash \(selected ?? "")?", isPresented: $confirming) {
                            Button("Erase and flash") {
                                if let selected, let image { session.start(engine: model.engine, port: selected, image: image) }
                            }
                        } message: {
                            Text("Everything on the board is replaced by the Glance \(channel == .stable ? "" : "preview ")firmware \(version ?? "") for the \(board.displayName). This takes about a minute; do not unplug it.")
                        }
                        Text("If it cannot connect: hold BOOT on the board, tap RST, release BOOT, and try again.")
                            .font(HUDFont.label(11)).foregroundStyle(palette.dim)
                    }
                    ResultPanel(session: session)
                }
                .padding(.leading, 22)
                .padding(.vertical, 12)
            }
            .scrollIndicators(.hidden)
            LogPanel(lines: session.log)
                .frame(width: 420)
                .padding(.trailing, 22)
                .padding(.vertical, 12)
        }
        .onAppear { if selected == nil { selected = model.ports.first(where: \.isLikelyBoard)?.path } }
        .onChange(of: model.ports) { if selected == nil { selected = model.ports.first(where: \.isLikelyBoard)?.path } }
    }

    private func boardName(_ path: String) -> String? {
        model.boards.first { if case .serial(let p) = $0.kind { return p == path && $0.identified } else { return false } }?.name
    }

    private func fileSize(_ url: URL) -> String {
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        return String(format: "%.0f KB", Double(bytes) / 1024)
    }
}

/// Which board: the 2.4" or the 2.8". Follows what the board on the port
/// reports until someone picks.
private struct BoardPanel: View {
    @Binding var choice: BoardModel?
    let board: BoardModel
    let reported: BoardModel?
    let channel: AppPaths.FirmwareChannel
    @Environment(\.palette) private var palette

    var body: some View {
        HUDPanel(title: "2 · Choose the board", trailing: reported.map { "This board: \($0.screenSize)" }) {
            HStack(alignment: .top, spacing: 12) {
                option(.esp32_2432S024, text: "The 2.4\" board, ESP32-2432S024 (printed on it as ESP32-024). USB-C.")
                option(.esp32_2432S028, text: "The 2.8\" board, ESP32-2432S028, the Cheap Yellow Display. Micro-USB, some also USB-C.")
            }
            if reported == nil {
                Text("The screen tells them apart: about 61 mm corner to corner on the 2.4\", 71 mm on the 2.8\".").font(HUDFont.label(11)).foregroundStyle(palette.dim)
            }
        }
    }

    private func option(_ b: BoardModel, text: String) -> some View {
        let on = board == b
        let available = AppPaths.firmware(channel, board: b) != nil
        return Button { choice = b } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Image(systemName: on ? "largecircle.fill.circle" : "circle").foregroundStyle(on ? palette.accent : palette.dim)
                    Text(b.screenSize).font(HUDFont.display(13, .heavy)).tracking(1.2).foregroundStyle(on ? palette.accent : palette.text)
                    Spacer()
                    Text(available ? b.model : "missing").font(HUDFont.mono(11)).foregroundStyle(palette.dim)
                }
                Text(text).font(HUDFont.label(11)).foregroundStyle(palette.dim).fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(PaintedFrame(name: on ? "panel-hi" : "row", tone: on ? .accent : .dim))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Stable or a preview, with what the difference means. Shown only when
/// the build has more than one channel.
private struct ChannelPanel: View {
    @Binding var channel: AppPaths.FirmwareChannel
    let channels: [AppPaths.FirmwareChannel]
    let board: BoardModel
    @Environment(\.palette) private var palette

    var body: some View {
        HUDPanel(title: "3 · Choose the firmware") {
            HStack(alignment: .top, spacing: 12) {
                if channels.contains(.stable) {
                    option(.stable, title: "Stable", text: "What most boards run. Pages, touch, agents and the deck, over USB.")
                }
                if channels.contains(.preview) {
                    option(.preview, title: "Preview", text: "The newest firmware, ahead of stable.")
                }
            }
            if channel == .preview {
                Text("If anything is off, flash Stable again: a board cannot be bricked this way.")
                    .font(HUDFont.label(11)).foregroundStyle(palette.warn)
            }
        }
    }

    private func option(_ c: AppPaths.FirmwareChannel, title: String, text: String) -> some View {
        let on = channel == c
        let available = AppPaths.firmware(c, board: board) != nil
        return Button { channel = c } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Image(systemName: on ? "largecircle.fill.circle" : "circle").foregroundStyle(on ? palette.accent : palette.dim)
                    Text(title.uppercased()).font(HUDFont.display(13, .heavy)).tracking(1.2).foregroundStyle(on ? palette.accent : palette.text)
                    Spacer()
                    Text(available ? (AppPaths.firmwareVersion(c, board: board) ?? "") : "missing").font(HUDFont.mono(11)).foregroundStyle(palette.dim)
                }
                Text(text).font(HUDFont.label(11)).foregroundStyle(palette.dim).fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(PaintedFrame(name: on ? "panel-hi" : "row", tone: on ? (c == .preview ? .warn : .accent) : .dim))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!available)
    }
}

private struct PortRow: View {
    let port: SerialDevice
    let selected: Bool
    let board: String?
    let action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? palette.accent : palette.dim)
                VStack(alignment: .leading, spacing: 2) {
                    Text(port.path).font(HUDFont.mono(13))
                    Text(detail).font(HUDFont.label(11)).foregroundStyle(palette.dim)
                }
                Spacer()
                if let board { Chip(text: "Glance · \(board)", tone: .ok) }
                Chip(text: likelihood, tone: port.isLikelyBoard ? .accent : .dim)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(PaintedFrame(name: "row", tone: selected ? .accent : .dim).opacity(selected ? 1 : 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var detail: String {
        var parts = [port.bridge.displayName]
        if let usb = port.usb {
            parts.append(usb.vidPid)
            if let p = usb.product { parts.append(p) }
        }
        return parts.joined(separator: " · ")
    }

    private var likelihood: String {
        switch port.likelihood {
        case .glanceBoard: return "Likely board"
        case .esp32Board: return "ESP32 bridge"
        case .possible: return "Maybe"
        case .unlikely: return "Other"
        }
    }
}

private struct ResultPanel: View {
    @ObservedObject var session: FlashSession
    @Environment(\.palette) private var palette

    var body: some View {
        switch session.phase {
        case .idle:
            EmptyView()
        case .running:
            HUDPanel(title: "Flashing", tone: .warn, highlighted: true, trailing: session.port) {
                Text(session.stage.uppercased()).font(HUDFont.display(14, .heavy)).foregroundStyle(palette.warn)
                ProgressView(value: session.fraction).tint(palette.warn)
                Text("\(Int(session.fraction * 100))%").font(HUDFont.mono(12)).foregroundStyle(palette.dim)
            }
        case .done(let chip):
            HUDPanel(title: "Flashed", tone: .ok, highlighted: true) {
                Text("Glance is on the board (\(chip)). It restarts and shows up under Boards in a few seconds.")
                    .font(HUDFont.label(13))
            }
        case .failed(let why):
            HUDPanel(title: "Flash failed", tone: .danger, highlighted: true) {
                Text(why).font(HUDFont.mono(12)).textSelection(.enabled)
                Text("The log on the right says where it stopped. Please include it when you report this.")
                    .font(HUDFont.label(11)).foregroundStyle(palette.dim)
                CopyButton(text: session.log.joined(separator: "\n"), label: "Copy log")
            }
        case .cancelled:
            HUDPanel(title: "Cancelled", tone: .warn) {
                Text("The board is in its bootloader until it is flashed again or reset.").font(HUDFont.label(12))
            }
        }
    }
}

private struct LogPanel: View {
    let lines: [String]
    @Environment(\.palette) private var palette

    var body: some View {
        HUDPanel(title: "Flasher log", tone: .dim, trailing: "\(lines.count) lines") {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        if lines.isEmpty {
                            Text("The flasher's conversation with the chip appears here.").foregroundStyle(palette.dim)
                        }
                        ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                            Text(line).id(i)
                        }
                    }
                    .font(HUDFont.mono(11))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 420)
                .onChange(of: lines.count) { proxy.scrollTo(lines.count - 1, anchor: .bottom) }
            }
            if !lines.isEmpty { CopyButton(text: lines.joined(separator: "\n"), label: "Copy log") }
        }
    }
}
#endif
