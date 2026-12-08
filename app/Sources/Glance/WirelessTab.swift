#if canImport(AppKit) && canImport(SwiftUI)
import AppKit
import GlanceProtocol
import GlanceRuntime
import SwiftUI

/// Boards on Wi-Fi: set one up while it is plugged in, see the ones on the
/// network with their signal, forget them. The password goes from the
/// field straight to the board over USB; the app does not keep it, log it
/// or write it anywhere, and the field is emptied as soon as it is sent.
struct WirelessTab: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 18) {
                    WirelessBoardsPanel()
                    HostPanel()
                }
                SetUpPanel()
                    .frame(width: 380)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
        }
        .scrollIndicators(.hidden)
    }
}

/// Four bars from a received signal strength.
struct SignalBars: View {
    let rssi: Int?
    @Environment(\.palette) private var palette

    var bars: Int {
        guard let rssi, rssi < 0 else { return 0 }
        return rssi >= -55 ? 4 : rssi >= -65 ? 3 : rssi >= -75 ? 2 : 1
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<4, id: \.self) { i in
                Rectangle()
                    .fill(i < bars ? (bars <= 1 ? palette.warn : palette.accent) : palette.edge)
                    .frame(width: 4, height: CGFloat(5 + i * 4))
            }
        }
        .accessibilityLabel(rssi.map { "signal \($0) dBm" } ?? "no signal")
    }
}

private struct WirelessBoardsPanel: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette
    @State private var busy: Set<String> = []
    @State private var problem: [String: String] = [:]

    var body: some View {
        let boards = model.wireless.filter { $0.link == .wifi || $0.pairedHere || $0.status?.configured == true }
        HUDPanel(title: "On Wi-Fi", trailing: "\(boards.filter { $0.link == .wifi }.count) connected") {
            if boards.isEmpty {
                Text("No board has been set up for Wi-Fi yet. Plug one in by USB-C and give it your network on the right; after that it finds this Mac by itself, anywhere on the network.")
                    .font(HUDFont.label(12)).foregroundStyle(palette.dim)
            }
            ForEach(boards, id: \.boardID) { info in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 12) {
                        if let snapshot = model.board(info.boardID), snapshot.identified {
                            BoardMirror(boardID: info.boardID, feed: model.feed(info.boardID), dimmed: info.link != .wifi, interactive: false)
                                .frame(width: 150)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(info.name.uppercased()).font(HUDFont.display(14, .heavy)).tracking(1.2).foregroundStyle(palette.text)
                                Chip(text: linkLabel(info), tone: info.link == .wifi ? .ok : .dim)
                            }
                            HStack(spacing: 10) {
                                SignalBars(rssi: info.link == .wifi ? info.status?.rssi : nil)
                                Text(signalText(info)).font(HUDFont.label(11)).foregroundStyle(palette.dim)
                            }
                            if let s = info.status {
                                Fact(key: "State", value: s.state.label, tone: s.state == .online ? .ok : s.state == .rejected ? .danger : .dim)
                                if !s.ssid.isEmpty { Fact(key: "Network", value: s.ssid) }
                                if let address = info.address ?? (s.address.isEmpty ? nil : s.address) { Fact(key: "Address", value: Demo.shownAddress(address), mono: true) }
                                if let error = s.lastErrorText { Fact(key: "Last error", value: error, tone: .warn) }
                                if s.connects > 0 { Fact(key: "Connects", value: "\(s.connects) · \(s.drops) dropped") }
                            }
                            Fact(key: "Pairing", value: pairing(info), tone: info.keyMatches == false ? .danger : nil)
                        }
                    }
                    HStack(spacing: 8) {
                        Button("Refresh") { model.engine.refreshWireless(info.boardID) }
                            .buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
                            .disabled(info.link == .none)
                        Button("Forget network") { forget(info) }
                            .buttonStyle(HUDButtonStyle(tone: .warn, compact: true))
                            .disabled(info.link == .none || busy.contains(info.boardID))
                            .help("The board forgets the network and its key and turns Wi-Fi off")
                        if info.pairedHere {
                            Button("Unpair") { model.engine.unpairWireless(info.boardID) }
                                .buttonStyle(HUDButtonStyle(tone: .danger, compact: true))
                                .help("For a lost board: forget its key here without asking it. It can no longer connect to this Mac.")
                        }
                        Spacer()
                        if let p = problem[info.boardID] { Text(p).font(HUDFont.label(11)).foregroundStyle(palette.warn).lineLimit(2) }
                    }
                }
                .padding(.vertical, 4)
                if info.boardID != boards.last?.boardID { Rectangle().fill(palette.edge).frame(height: 1) }
            }
        }
    }

    private func linkLabel(_ info: BoardWirelessInfo) -> String {
        switch info.link {
        case .wifi: return "wi-fi"
        case .usb: return "usb"
        case .virtual: return "virtual"
        case .none: return "away"
        }
    }

    private func signalText(_ info: BoardWirelessInfo) -> String {
        guard info.link == .wifi, let rssi = info.status?.rssi, rssi < 0 else {
            return info.link == .usb ? "plugged in; Wi-Fi waits as standby" : "not on the network now"
        }
        let words = rssi >= -55 ? "excellent" : rssi >= -65 ? "good" : rssi >= -75 ? "fair" : "weak"
        return "\(rssi) dBm · \(words)"
    }

    private func pairing(_ info: BoardWirelessInfo) -> String {
        if !info.pairedHere { return "not paired with this Mac" }
        switch info.keyMatches {
        case true?: return "paired with this Mac"
        case false?: return "the board holds another key: set it up again"
        case nil: return "key stored here"
        }
    }

    private func forget(_ info: BoardWirelessInfo) {
        busy.insert(info.boardID)
        problem[info.boardID] = nil
        model.engine.forgetWireless(info.boardID) { result in
            DispatchQueue.main.async {
                busy.remove(info.boardID)
                if case .failure(let error) = result { problem[info.boardID] = error.description }
            }
        }
    }
}

private struct HostPanel: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette

    var body: some View {
        let host = model.wirelessHost
        HUDPanel(title: "This Mac", tone: host.error == nil ? .accent : .warn, trailing: host.running ? "listening" : "off") {
            if host.running, let port = host.port {
                Fact(key: "Port", value: "UDP and TCP \(port)", mono: true)
            }
            Fact(key: "Paired boards", value: "\(host.pairedBoards.count)")
            if host.stats.queries > 0 || host.stats.accepted > 0 {
                Fact(key: "Seen", value: "\(host.stats.queries) look-ups · \(host.stats.accepted) connections · \(host.stats.refused) refused")
            }
            if let error = host.error { Fact(key: "Problem", value: error, tone: .warn) }
            Text("Boards find this Mac with a broadcast on the local network and prove they were paired here with a key only they and this Mac hold. Nothing goes through the internet. If macOS asks whether Glance may accept incoming connections, allow it.")
                .font(HUDFont.label(11)).foregroundStyle(palette.dim)
        }
    }
}

private struct SetUpPanel: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette
    @State private var board: String?
    @State private var ssid = ""
    @State private var password = ""
    @State private var sending = false
    @State private var result: (ok: Bool, text: String)?

    var body: some View {
        let usb = model.wireless.filter { $0.link == .usb }
        HUDPanel(title: "Set up Wi-Fi", highlighted: !usb.isEmpty) {
            Text("Wi-Fi is set up over the USB cable, so nobody on the network can do it for you. The board keeps the network; this Mac keeps only the pairing key.")
                .font(HUDFont.label(12)).foregroundStyle(palette.dim)
            if usb.isEmpty {
                HStack(spacing: 10) {
                    HUDIcon(name: "usb", tone: .dim, size: 26)
                    Text("Plug a board in by USB-C to set it up. Virtual boards have no Wi-Fi.")
                        .font(HUDFont.label(12, bold: true)).foregroundStyle(palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 6)
            } else {
                Caption(text: "Board")
                HStack(spacing: 8) {
                    ForEach(usb, id: \.boardID) { info in
                        Button(info.name) { board = info.boardID }
                            .buttonStyle(HUDButtonStyle(tone: chosen(usb)?.boardID == info.boardID ? .accent : .dim, compact: true))
                    }
                }
                if let info = chosen(usb), !info.firmwareSupportsWireless {
                    Text("This board's firmware has no Wi-Fi. Flash the preview firmware (0.3) first.")
                        .font(HUDFont.label(11)).foregroundStyle(palette.warn)
                    Button("Open Flash") { model.tab = .flash }
                        .buttonStyle(HUDButtonStyle(tone: .warn, compact: true))
                }
            }
            Caption(text: "Network name")
            TextField("", text: $ssid, prompt: Text("2.4 GHz network"))
                .textFieldStyle(.plain).font(HUDFont.label(13))
                .padding(8).background(PaintedFrame(name: "row", tone: .dim))
            Caption(text: "Password")
            SecureField("", text: $password, prompt: Text("sent to the board, not kept here"))
                .textFieldStyle(.plain).font(HUDFont.label(13))
                .padding(8).background(PaintedFrame(name: "row", tone: .dim))
                .privacySensitive()
            Text("The board's radio does 2.4 GHz only. A 5 GHz-only network will not show up.")
                .font(HUDFont.label(11)).foregroundStyle(palette.dim)
            HStack {
                Button(sending ? "Sending…" : "Send to board") { send(usb) }
                    .buttonStyle(HUDButtonStyle(compact: true))
                    .disabled(sending || ssid.isEmpty || chosen(usb)?.firmwareSupportsWireless != true)
                Spacer()
            }
            if let result {
                Text(result.text).font(HUDFont.label(12, bold: result.ok)).foregroundStyle(result.ok ? palette.ok : palette.warn)
            }
        }
    }

    private func chosen(_ usb: [BoardWirelessInfo]) -> BoardWirelessInfo? {
        usb.first { $0.boardID == board } ?? usb.first
    }

    private func send(_ usb: [BoardWirelessInfo]) {
        guard let info = chosen(usb) else { return }
        let secret = password
        // Out of the view's state at once: nothing keeps it after this.
        password = ""
        sending = true
        result = nil
        model.engine.setUpWireless(info.boardID, ssid: ssid, password: secret) { outcome in
            DispatchQueue.main.async {
                sending = false
                switch outcome {
                case .success:
                    result = (true, "\(info.name) has the network. Unplug it and give it power anywhere: it joins and finds this Mac.")
                case .failure(let error):
                    result = (false, error.description.prefix(1).uppercased() + error.description.dropFirst() + ".")
                }
            }
        }
    }
}
#endif
