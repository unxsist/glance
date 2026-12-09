import Foundation
import GlanceControl
import GlanceCore
import GlanceProtocol

// Boards on Wi-Fi (docs/wireless.md): the engine side. Pairing happens over
// USB (NET_JOIN with a fresh key); afterwards `WirelessHost` answers the
// board's discovery and accepts its connection, and the board gets an
// ordinary `BoardLink` whose transport happens to be an encrypted socket.
// Everything else in the engine treats it like any other board.

/// Where the engine's wireless listener stands.
public struct WirelessHostStatus: Equatable, Sendable {
    /// Listening for boards.
    public var running = false
    public var port: UInt16?
    public var bind = "0.0.0.0"
    /// Why it is not running, when it should be.
    public var error: String?
    /// Boards with a pairing key on this host.
    public var pairedBoards: [String] = []
    public var stats = WirelessHost.Stats()

    public init() {}
}

/// One board's wireless side, for UIs (`GlanceEngine.wirelessInfo`).
public struct BoardWirelessInfo: Equatable, Sendable {
    public enum Link: String, Sendable {
        case usb, wifi, virtual, none
    }

    public var boardID: String
    public var name: String
    /// How the board is attached right now.
    public var link: Link
    /// The firmware can do Wi-Fi (0.3+). Unknown boards (never seen) report false.
    public var firmwareSupportsWireless: Bool
    /// This host holds a pairing key for the board.
    public var pairedHere: Bool
    /// The board's last report (NET_STATUS); nil until it sent one. Never
    /// carries the password.
    public var status: WirelessStatus?
    /// The board holds this host's key (compared by key id), when known.
    public var keyMatches: Bool?
    /// The board's address on the network, when connected over Wi-Fi.
    public var address: String?
}

/// Why a wireless setup or forget did not happen.
public enum WirelessSetupError: Error, Equatable, Sendable, CustomStringConvertible {
    case noSuchBoard
    /// Network settings go over USB only.
    case notOnUSB
    /// The board's firmware has no Wi-Fi (before 0.3).
    case firmwareTooOld(String)
    case invalid(String)
    /// The board did not confirm within a few seconds.
    case noAnswer
    case notConnected

    public var description: String {
        switch self {
        case .noSuchBoard: return "no such board"
        case .notOnUSB: return "the board must be connected over USB to set up Wi-Fi"
        case .firmwareTooOld(let v): return "firmware \(v) has no Wi-Fi; flash 0.3 or later"
        case .invalid(let why): return why
        case .noAnswer: return "the board did not confirm; is it still connected?"
        case .notConnected: return "the board is not connected"
        }
    }
}

/// Engine-queue state of the wireless side.
final class WirelessState {
    var host: WirelessHost?
    var store: PairingStore
    var error: String?
    /// Between startWireless and stopWireless; a failed listen retries meanwhile.
    var active = false
    var retryScheduled = false
    /// Last NET_STATUS per board, with the engine time it arrived.
    var statuses: [String: (status: WirelessStatus, at: Double)] = [:]
    /// Setup and forget calls waiting for the board's answer.
    var waiters: [String: [(WirelessStatus) -> Void]] = [:]

    init(store: PairingStore) { self.store = store }
}

/// The `wireless` object in the config:
///
///     "wireless": { "enabled": "auto", "port": 47478, "bind": "0.0.0.0", "deadAfter": 8 }
///
/// `enabled` "auto" (the default) listens once this host has paired a board.
struct WirelessSettings {
    enum Enabled { case auto, on, off }
    var enabled = Enabled.auto
    var port = WirelessWire.defaultPort
    var bind = "0.0.0.0"
    var deadAfter = 8.0

    init(_ json: GlanceControl.JSONValue?) {
        guard let json else { return }
        if let b = json["enabled"]?.bool { enabled = b ? .on : .off }
        if json["enabled"]?.string == "auto" { enabled = .auto }
        if let p = json["port"]?.int, p >= 0, p < 65536 { port = UInt16(p) }
        if let b = json["bind"]?.string, WirelessJoin.ipv4(b) != nil { bind = b }
        if let d = json["deadAfter"]?.double, d >= 1, d <= 120 { deadAfter = d }
    }
}

extension BoardLink {
    /// Where the link goes, for log lines.
    var place: String {
        switch source {
        case .serial(let d): return "on \(d.path)"
        case .virtual: return "virtual"
        case .wireless(let a): return "on Wi-Fi at \(a.host)"
        }
    }

    var isWireless: Bool {
        if case .wireless = source { return true }
        return false
    }
}

extension GlanceEngine {
    // MARK: - Public API (any thread)

    /// The listener's state and the boards paired with this host.
    public var wirelessHostStatus: WirelessHostStatus {
        sync {
            let w = wirelessState
            let s = WirelessSettings(config.extra["wireless"])
            var st = WirelessHostStatus()
            st.running = w.host?.isRunning ?? false
            st.port = w.host?.port
            st.bind = s.bind
            st.error = w.error
            st.pairedBoards = w.store.boardIDs
            st.stats = w.host?.stats ?? WirelessHost.Stats()
            return st
        }
    }

    /// Every known board's wireless side.
    public var wirelessBoards: [BoardWirelessInfo] {
        sync { controllers.values.sorted { $0.order < $1.order }.map { wirelessInfoLocked($0) } }
    }

    public func wirelessInfo(_ boardID: String) -> BoardWirelessInfo? {
        sync { controllers[boardID].map { wirelessInfoLocked($0) } }
    }

    /// Pairs a board that is connected over USB with this host and gives it
    /// the network to join: a fresh pairing key is made and stored here
    /// (replacing any earlier one), then sent with the network name and
    /// password. The password is not stored on this host and never comes
    /// back from the board. `completion` runs on the engine queue with the
    /// board's confirmation, or an error after 4 s without one.
    public func setUpWireless(_ boardID: String, ssid: String, password: String, hints: [String]? = nil,
                              completion: @escaping (Result<WirelessStatus, WirelessSetupError>) -> Void) {
        queue.async { [self] in
            guard let c = controllers[boardID] else { return completion(.failure(.noSuchBoard)) }
            guard let link = c.link, !link.isClosed, link.session.state == .ready else { return completion(.failure(.notConnected)) }
            guard case .serial = link.source else { return completion(.failure(c.isVirtual ? .invalid("virtual boards have no Wi-Fi") : .notOnUSB)) }
            guard c.info?.flags.contains(.wireless) == true else {
                return completion(.failure(.firmwareTooOld(c.info?.firmwareString ?? "?")))
            }
            // Before a key is made: a computer whose crypto library cannot
            // run the link (an old Windows) says so instead of pairing.
            if let reason = GlanceCrypto.unavailableReason { return completion(.failure(.invalid(reason))) }
            let settings = WirelessSettings(config.extra["wireless"])
            ensureWirelessHost()
            // The port the host really listens on (the setting may be 0: any).
            let port = wirelessState.host?.port ?? settings.port
            var join = WirelessJoin(ssid: ssid, password: password, key: [UInt8](repeating: 1, count: 32), port: port,
                                    hints: hints ?? defaultWirelessHints(settings))
            do { try join.validate() } catch { return completion(.failure(.invalid("\(error)"))) }
            join.key = wirelessState.store.newKey(for: boardID, ssid: ssid)
            let packet: Packet
            do { packet = try .netJoin(join) } catch { return completion(.failure(.invalid("\(error)"))) }
            let keyID = WirelessWire.keyID(join.key)
            awaitWireless(boardID, timeout: 4, until: { $0.configured && $0.keyID == keyID }, completion: completion)
            link.session.send(packet)
            log("board \(c.name): Wi-Fi set up for network \"\(ssid)\"; pairing key stored")
            emit(.boards)
        }
    }

    /// Tells a connected board (USB or Wi-Fi) to forget its network and
    /// pairing key and turn Wi-Fi off, and forgets the key here. A Wi-Fi
    /// link to the board is closed once it answered (or did not in time):
    /// the key it was opened with is gone.
    public func forgetWireless(_ boardID: String, completion: @escaping (Result<WirelessStatus, WirelessSetupError>) -> Void) {
        queue.async { [self] in
            guard let c = controllers[boardID] else { return completion(.failure(.noSuchBoard)) }
            wirelessState.store.remove(boardID)
            guard let link = c.link, !link.isClosed, link.session.state == .ready else {
                closeWirelessLinks(boardID)
                return completion(.failure(.notConnected))
            }
            awaitWireless(boardID, timeout: 4, until: { !$0.configured }) { [weak self] result in
                self?.closeWirelessLinks(boardID)
                completion(result)
            }
            link.session.send(.netForget)
            log("board \(c.name): told to forget its network")
            emit(.boards)
        }
    }

    /// Forgets this host's pairing key for a board, without telling the
    /// board (a lost or stolen board): it can no longer connect here.
    public func unpairWireless(_ boardID: String) {
        queue.async { [self] in
            wirelessState.store.remove(boardID)
            closeWirelessLinks(boardID)
            log("board \(boardID): pairing key removed from this host")
            emit(.boards)
        }
    }

    /// Asks a connected board for a fresh NET_STATUS.
    public func refreshWireless(_ boardID: String) {
        queue.async { [self] in
            guard let link = controllers[boardID]?.link, link.session.state == .ready else { return }
            link.session.send(.netQuery)
        }
    }

    // MARK: - Engine hooks (engine queue)

    /// Called from `start()`.
    func startWireless() {
        wirelessState.active = true
        let s = WirelessSettings(config.extra["wireless"])
        if s.enabled == .on || (s.enabled == .auto && !wirelessState.store.isEmpty) { ensureWirelessHost() }
    }

    /// Called from `stop()`.
    func stopWireless() {
        wirelessState.active = false
        wirelessState.host?.stop()
        wirelessState.host = nil
    }

    /// Called from `makeLink` for every link: NET_STATUS reports, and a
    /// NET_QUERY whenever a board with Wi-Fi firmware becomes ready (reports
    /// sent before the board was known on this link are dropped).
    func attachWireless(_ link: BoardLink) {
        if link.isWireless {
            // Wi-Fi stalls for a few hundred ms now and then (retries,
            // interference, the access point's own housekeeping): a missing
            // ACK waits longer before forcing a full repaint than on USB.
            // A link that is really gone is closed by SecureTransport's
            // watchdog (`deadAfter`).
            link.session.timing.ackMargin = 2.5
            link.session.timing.silenceTimeout = 6
        }
        link.session.onOtherPacket = { [weak self, weak link] packet in
            guard let self, let status = packet.netStatus, let c = link?.board else { return }
            self.wirelessStatusArrived(c.id, status)
        }
        let forward = link.session.onStateChange
        link.session.onStateChange = { [weak link] state in
            forward?(state)
            guard state == .ready, let link, let info = link.board?.info, info.flags.contains(.wireless) else { return }
            link.session.send(.netQuery)
        }
    }

    /// Called from `received()` when a board shows up on a second link.
    /// USB wins: a wireless link for a board that is live on USB is closed
    /// (the firmware does not dial while a host talks over USB, so this only
    /// happens in the moment of plugging in). Returns true when the new link
    /// was refused.
    func refuseSecondLink(_ c: BoardController, _ link: BoardLink) -> Bool {
        // The board only dials out when it has not heard a host on USB for
        // seconds, so a USB link that is not `.ready` (silent, resyncing) is
        // stale: let Wi-Fi take over, and USB takes back over when it speaks.
        guard link.isWireless, let old = c.link, old !== link, !old.isClosed, !old.isWireless,
              old.session.state == .ready else { return false }
        log("board \(c.name) also dialled in over Wi-Fi while live on USB; keeping USB")
        link.session.close()
        return true
    }

    /// The `kind` a snapshot shows.
    func boardKind(_ c: BoardController) -> BoardKind {
        if c.isVirtual { return .virtual }
        if let link = c.link, case .wireless(let a) = link.source { return .wireless(address: a.host) }
        return .serial(path: c.link?.portPath ?? c.lastPath ?? "")
    }

    /// The keys file: next to a config given explicitly (so test and demo
    /// engines stay self-contained), else `PairingStore.defaultURL`;
    /// `$GLANCE_WIRELESS_KEYS` overrides both.
    func makeWirelessState() -> WirelessState {
        let url: URL
        if let env = ProcessInfo.processInfo.environment["GLANCE_WIRELESS_KEYS"], !env.isEmpty {
            url = URL(fileURLWithPath: env)
        } else if options.configURL != nil {
            url = configURL.deletingLastPathComponent().appendingPathComponent("wireless-keys.json")
        } else {
            url = PairingStore.defaultURL
        }
        return WirelessState(store: PairingStore(url: url))
    }

    // MARK: - Internals

    /// Closes every Wi-Fi link of a board: the one it uses and one still
    /// waiting for its INFO (`links` holds both by the id it proved).
    private func closeWirelessLinks(_ boardID: String) {
        if let link = controllers[boardID]?.link, link.isWireless, !link.isClosed { link.session.close() }
        if let link = links["wifi:" + boardID], !link.isClosed { link.session.close() }
    }

    private func ensureWirelessHost() {
        let w = wirelessState
        guard w.host == nil else { return }
        let s = WirelessSettings(config.extra["wireless"])
        guard s.enabled != .off else { return }
        if let reason = GlanceCrypto.unavailableReason {
            // Not something a retry fixes.
            if w.error != reason { log("wireless: not listening for boards: \(reason)") }
            w.error = reason
            return
        }
        var o = WirelessHost.Options()
        o.port = s.port
        o.bind = s.bind
        o.deadAfter = s.deadAfter
        let host = WirelessHost(options: o, store: w.store)
        host.log = { [weak self] line in self?.log(line) }
        host.onBoard = { [weak self] transport, uid, peer in
            guard let self else { transport.close(); return }
            self.queue.async { self.wirelessBoardConnected(transport, uid: uid, peer: peer) }
        }
        do {
            try host.start()
            w.host = host
            w.error = nil
            log("wireless: listening for boards on \(s.bind):\(host.port ?? s.port) (TCP and UDP)")
        } catch {
            w.error = "\(error)"
            log("wireless: cannot listen on \(s.bind):\(s.port): \(error); trying again in 5 s")
            // The port may be free again soon (a host that just quit).
            if !w.retryScheduled {
                w.retryScheduled = true
                queue.asyncAfter(deadline: .now() + 5) { [weak self] in
                    w.retryScheduled = false
                    guard let self, w.active else { return }
                    self.ensureWirelessHost()
                }
            }
        }
    }

    private func wirelessBoardConnected(_ transport: SecureTransport, uid: [UInt8], peer: SocketAddress) {
        let key = "wifi:" + uid.map { String(format: "%02x", $0) }.joined()
        if let old = links[key], !old.isClosed {
            // The board dialled again (it lost the old connection first; this
            // host had not noticed yet).
            old.session.close()
        }
        let link = makeLink(.wireless(peer), transport: transport)
        // The board is who it proved to be in the handshake, not who its
        // INFO says: otherwise the key of one board (read out of its flash)
        // would let it take over any other board's pages and touches.
        let proven = String(key.dropFirst(5))
        let onInfo = link.session.onInfo
        link.session.onInfo = { [weak self, weak link] info in
            guard info.boardID == proven else {
                self?.log("wireless: the board that proved \(proven) at \(peer.host) claims to be board \(info.boardID); closing")
                link?.session.close()
                return
            }
            onInfo?(info)
        }
        links[key] = link
        let forward = link.session.onStateChange
        link.session.onStateChange = { [weak self, weak link] state in
            forward?(state)
            guard let self, let link, state == .closed, self.links[key] === link else { return }
            self.links[key] = nil
        }
        log("wireless: board \(key.dropFirst(5)) connected from \(peer.host)")
        transport.start()
        link.session.start()
        emit(.boards)
    }

    private func wirelessStatusArrived(_ boardID: String, _ status: WirelessStatus) {
        let w = wirelessState
        let old = w.statuses[boardID]?.status
        w.statuses[boardID] = (status, time)
        if let waiters = w.waiters.removeValue(forKey: boardID) {
            for f in waiters { f(status) }
        }
        if old?.state != status.state, let c = controllers[boardID] {
            log("board \(c.name): Wi-Fi \(status.stateLabel.lowercased())\(status.address.isEmpty ? "" : " at \(status.address)")")
        }
        emit(.boards)
    }

    private func awaitWireless(_ boardID: String, timeout: Double, until done: @escaping (WirelessStatus) -> Bool,
                               completion: @escaping (Result<WirelessStatus, WirelessSetupError>) -> Void) {
        // Engine-queue confined; a class so the timeout and the waiter share it.
        final class Once: @unchecked Sendable { var finished = false }
        let once = Once()
        func waitNext() {
            wirelessState.waiters[boardID, default: []].append { status in
                guard !once.finished else { return }
                if done(status) {
                    once.finished = true
                    completion(.success(status))
                } else {
                    waitNext()
                }
            }
        }
        waitNext()
        queue.asyncAfter(deadline: .now() + timeout) {
            guard !once.finished else { return }
            once.finished = true
            completion(.failure(.noAnswer))
        }
    }

    private func defaultWirelessHints(_ s: WirelessSettings) -> [String] {
        if s.bind != "0.0.0.0" { return [s.bind] }
        // Private LAN addresses first; container bridges last.
        let all = GlanceEngine.lanAddresses()
        let ranked = all.sorted { a, b in
            func rank(_ x: String) -> Int { x.hasPrefix("192.168.") ? 0 : x.hasPrefix("10.") ? 1 : x.hasPrefix("172.17.") || x.hasPrefix("172.18.") ? 3 : 2 }
            return rank(a) < rank(b)
        }
        return Array(ranked.prefix(4))
    }

    private func wirelessInfoLocked(_ c: BoardController) -> BoardWirelessInfo {
        let w = wirelessState
        let link: BoardWirelessInfo.Link
        var address: String?
        if c.isVirtual { link = .virtual }
        else if let l = c.link, !l.isClosed {
            if case .wireless(let a) = l.source { link = .wifi; address = a.host } else { link = .usb }
        } else { link = .none }
        let entry = w.store.entry(c.id)
        let status = w.statuses[c.id]?.status
        var matches: Bool?
        if let status, status.configured {
            matches = entry.map { WirelessWire.keyID($0.key) == status.keyID } ?? false
        }
        return BoardWirelessInfo(boardID: c.id, name: c.name, link: link,
                                 firmwareSupportsWireless: c.info?.flags.contains(.wireless) ?? false,
                                 pairedHere: entry != nil, status: status, keyMatches: matches, address: address)
    }
}
