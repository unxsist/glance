import Foundation
import GlanceCore

/// A stand-in for a board on Wi-Fi: the `VirtualBoard` model of the firmware
/// with the firmware's wireless behaviour around it (docs/wireless.md),
/// speaking the real thing over real sockets: UDP discovery, the TCP
/// handshake, encrypted records. It can also be "plugged in" over a byte
/// link standing for USB (a pseudo-terminal in `glance-proto wifi-board`),
/// where it accepts NET_JOIN like a board and prefers that host while it
/// talks, as the firmware does.
///
/// The radio is simulated: the board "joins" when its stored network name
/// is one of `Options.networks` (any, when that is empty). Everything after
/// joining is real networking. It mirrors the firmware's state machine
/// (`gn_net.c`), with the same states, order and timings unless `Options`
/// shortens them for tests.
public final class WirelessBoard: @unchecked Sendable {
    /// What pairing stored, as the firmware keeps it in NVS.
    public struct Stored: Codable, Equatable, Sendable {
        public var ssid: String
        public var password: String
        public var key: String          // hex
        public var port: UInt16
        public var hints: [String]
        public var lastHost: String?
        public var lastPort: UInt16?

        public init(ssid: String, password: String, key: [UInt8], port: UInt16, hints: [String] = [],
                    lastHost: String? = nil, lastPort: UInt16? = nil) {
            self.ssid = ssid
            self.password = password
            self.key = key.map { String(format: "%02x", $0) }.joined()
            self.port = port
            self.hints = hints
            self.lastHost = lastHost
            self.lastPort = lastPort
        }

        init(ssid: String, password: String, key: String, port: UInt16, hints: [String], lastHost: String?, lastPort: UInt16?) {
            self.ssid = ssid
            self.password = password
            self.key = key
            self.port = port
            self.hints = hints
            self.lastHost = lastHost
            self.lastPort = lastPort
        }

        var keyBytes: [UInt8] { stride(from: 0, to: key.count, by: 2).compactMap { UInt8(key.dropFirst($0).prefix(2), radix: 16) } }
    }

    public struct Options: Sendable {
        /// Network names the simulated radio can join; empty: any.
        public var networks: [String] = []
        /// The board's own address as shown in its status.
        public var address = "127.0.0.1"
        /// Send from `address` (bind the sockets to it), so a host sees
        /// this board at its own address: 127.0.0.x in tests.
        public var bindToAddress = false
        /// Where discovery queries go besides the stored hints: the limited
        /// broadcast on a real network; loopback in tests.
        public var discoveryTargets: [String] = ["255.255.255.255"]
        /// Where pairing is saved; nil keeps it in memory.
        public var statePath: URL?
        /// Seconds; the firmware's values by default.
        public var joinDelay = 0.3
        public var joinTimeout = 20.0
        public var queryFast = 1.0
        public var querySlow = 3.0
        public var connectTimeout = 4.0
        public var handshakeTimeout = 5.0
        public var silence = 10.0
        public var rejectedRetry = 30.0
        /// A host talking over USB within this many seconds keeps Wi-Fi in standby.
        public var usbActiveWindow = 5.0
        /// The id this board claims in discovery and the handshake, when it
        /// is not its own: models a hostile board that holds another board's
        /// pairing key (tests only). nil: `board.uid`, as the firmware does.
        public var linkUID: [UInt8]?
        public init() {}
    }

    public let board: VirtualBoard
    public let options: Options
    public var onLog: ((String) -> Void)?
    /// Bytes for the USB host (the pseudo-terminal).
    public var usbSend: ((Data) -> Void)?

    private let q: DispatchQueue
    private var timer: DispatchSourceTimer?
    private var stored: Stored?
    private var state: WirelessStatus.State = .off
    private var stateAt = 0.0
    private var joinRetry = 5.0
    private var joinedAt: Double?
    private var udp: UDPSocket?
    private var nonce = GlanceCrypto.secureRandomBytes(8)
    private var prevNonce = GlanceCrypto.secureRandomBytes(8)
    private var queries = 0
    private var lastQuery = -1e9
    private var triedLast = false
    private var host: SocketAddress?
    private var connection: StreamConnection?
    private var channel: SecureChannel?
    private var dialToken = 0
    private var lastRx = 0.0
    private var onlineAt = 0.0
    private var backoff = 0.0
    private var lastError: UInt8 = 0
    private var connects = 0
    private var drops = 0
    private var usbHeard = -1e9
    private var usbFramer = PacketFramer()
    private var feedingFromUSB = false
    private var frozen = false
    private let clock: () -> Double

    public init(board: VirtualBoard, options: Options = Options(), clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.board = board
        self.options = options
        self.clock = clock
        q = DispatchQueue(label: "glance.wirelessboard.\(board.uid.map { String(format: "%02x", $0) }.joined())")
        board.reportedFirmware = (0, 3, 0)
        board.extraInfoFlags = [.wireless]
        board.onSend = { [weak self] data in self?.fromBoard(data) }
        board.extensionHandler = { [weak self] type, payload in self?.extensionPacket(type, payload) ?? [] }
        if let path = options.statePath, let data = try? Data(contentsOf: path) {
            stored = try? JSONDecoder().decode(Stored.self, from: data)
        }
        if stored != nil { board.extraInfoFlags = [.wireless, .wirelessConfigured] }
        q.setSpecific(key: WirelessBoard.onQueue, value: ObjectIdentifier(self))
    }

    // MARK: - Public

    /// Boots the board and starts the wireless state machine.
    public func start() {
        q.sync {
            board.boot()
            reconfigure()
            let t = DispatchSource.makeTimerSource(queue: q)
            t.schedule(deadline: .now() + 0.02, repeating: 0.02)
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
        }
    }

    /// Power off: everything stops without a goodbye.
    public func stop() {
        q.sync {
            timer?.cancel()
            timer = nil
            connection?.close()
            connection = nil
            udp = nil
        }
    }

    /// Simulates pulled power on the network side: nothing more is sent or
    /// read, and the TCP connection stays open (no FIN reaches the host).
    public func freeze() { q.sync { frozen = true } }

    /// Bytes from the USB host.
    public func usbReceive(_ data: Data) {
        q.async { [self] in
            guard !frozen else { return }
            for event in usbFramer.push(data) {
                if case .packet(let p) = event {
                    if p == .bye { usbHeard = -1e9 } else { usbHeard = clock() }
                }
            }
            feedingFromUSB = true
            board.receive(data)
            feedingFromUSB = false
            updateUSB()
        }
    }

    /// The USB host went away (the cable was pulled).
    public func usbDetached() {
        q.async { [self] in
            usbSend = nil
            usbHeard = -1e9
            updateUSB()
        }
    }

    public var status: WirelessStatus { q.sync { statusLocked() } }
    public var storedSettings: Stored? { q.sync { stored } }

    /// Taps the screen like a finger: down, then up.
    public func tap(_ point: Point) {
        board.touch(.down, at: point)
        board.touch(.up, at: point)
    }

    // MARK: - State machine (on q)

    private func log(_ s: String) { onLog?(s) }

    private func enter(_ s: WirelessStatus.State) {
        let changed = s != state
        if changed { log("wifi: \(s.label.lowercased())") }
        state = s
        stateAt = clock()
        // Like the firmware: every change goes to whichever host is listening.
        if changed, stored != nil { board.sendPacket(statusLocked().packet) }
    }

    private var usbActive: Bool { usbSend != nil && clock() - usbHeard < options.usbActiveWindow }

    private func reconfigure() {
        dropLink()
        joinRetry = 5
        backoff = 0
        joinedAt = nil
        udp = nil
        guard stored != nil else {
            enter(.off)
            return
        }
        enter(.joining)
    }

    private func save() {
        guard let path = options.statePath else { return }
        if let stored, let data = try? JSONEncoder().encode(stored) {
            try? FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: path, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: path)
        }
    }

    private var radioUp: Bool { joinedAt != nil }

    private var localAddress: SocketAddress? {
        options.bindToAddress ? SocketAddress(options.address, port: 0) : nil
    }

    private func tick() {
        guard !frozen else { return }
        board.tick()
        let now = clock()
        if usbSend != nil { updateUSB() }
        guard let s = stored else { return }
        // Radio.
        if joinedAt == nil, state == .joining {
            let inRange = options.networks.isEmpty || options.networks.contains(s.ssid)
            if inRange, now - stateAt >= options.joinDelay {
                joinedAt = now
                do {
                    udp = try UDPSocket(bind: localAddress ?? SocketAddress(ip: 0, port: 0))
                } catch {
                    log("wifi: no UDP socket: \(error)")
                }
                log("wifi: joined \(s.ssid) as \(options.address)")
                lost(fresh: true)
            } else if now - stateAt >= options.joinTimeout {
                enter(.noNetwork)
            }
        }
        if let udp {
            while let (bytes, from) = udp.receive() { datagram(bytes, from: from) }
        }
        switch state {
        case .off, .standby, .handshake, .online:
            if state == .online, now - lastRx >= options.silence {
                log("wifi: host silent for \(Int(options.silence)) s")
                drops += 1
                lost(fresh: true)
            } else if state == .handshake, now - stateAt >= options.handshakeTimeout {
                lost(fresh: true)
            }
        case .joining:
            break
        case .noNetwork:
            if now - stateAt >= joinRetry {
                joinRetry = min(60, joinRetry * 2)
                enter(.joining)
            }
        case .seeking:
            if now - stateAt < backoff { break }
            if !triedLast, let h = s.lastHost, let p = s.lastPort, let a = SocketAddress(h, port: p) {
                triedLast = true
                dial(a)
            } else if now - lastQuery >= (queries < 5 ? options.queryFast : options.querySlow) {
                sendQueries(s)
            }
        case .connecting:
            if now - stateAt >= options.connectTimeout + 0.5 { enter(.seeking) }
        case .rejected:
            if now - stateAt >= options.rejectedRetry { startSeeking(fresh: true) }
        }
    }

    private func startSeeking(fresh: Bool) {
        queries = 0
        lastQuery = -1e9
        if fresh { triedLast = false }
        enter(.seeking)
    }

    /// Like `link_lost` in gn_net.c.
    private func lost(fresh: Bool) {
        noteLinkEnd()
        dropLink()
        if stored == nil { enter(.off) }
        else if !radioUp { enter(.joining) }
        else if usbActive { enter(.standby) }
        else { startSeeking(fresh: fresh) }
    }

    /// Like `note_link_end` in gn_net.c: a link that ends in the handshake
    /// or within 5 s of opening makes the next round wait (1 s doubling to
    /// 30 s); one that lasted resets the wait.
    private func noteLinkEnd() {
        guard state == .handshake || state == .online else { return }
        if state == .online, clock() - onlineAt >= 5 { backoff = 0 }
        else { backoff = backoff == 0 ? 1 : min(30, backoff * 2) }
    }

    private func dropLink() {
        dialToken += 1
        // Flushed: a last report (NET_STATUS after NET_FORGET) still goes out,
        // as lwIP sends queued data before the FIN on the board.
        connection?.close(flush: true)
        connection = nil
        channel = nil
    }

    private func updateUSB() {
        guard stored != nil, radioUp else { return }
        if usbActive {
            if state != .standby && state != .joining && state != .noNetwork {
                log("wifi: a host talks over USB; standby")
                dropLink()
                enter(.standby)
            }
        } else if state == .standby {
            startSeeking(fresh: true)
        }
    }

    private var linkUID: [UInt8] { options.linkUID ?? board.uid }

    private func sendQueries(_ s: Stored) {
        if queries % 3 == 0 {
            prevNonce = nonce
            nonce = GlanceCrypto.secureRandomBytes(8)
        }
        let query = WirelessWire.Query(uid: linkUID, nonce: nonce, keyID: WirelessWire.keyID(s.keyBytes)).bytes
        var targets = options.discoveryTargets + s.hints
        if let last = s.lastHost { targets.append(last) }
        for t in targets {
            if let a = SocketAddress(t, port: s.port) { udp?.send(query, to: a) }
        }
        queries += 1
        lastQuery = clock()
    }

    private func datagram(_ bytes: [UInt8], from: SocketAddress) {
        guard state == .seeking, let s = stored else { return }
        guard let port = WirelessWire.checkOffer(bytes, key: s.keyBytes, uid: linkUID, nonce: nonce)
                ?? WirelessWire.checkOffer(bytes, key: s.keyBytes, uid: linkUID, nonce: prevNonce) else {
            log("wifi: ignored a datagram from \(from) that is not an offer for this board")
            return
        }
        log("wifi: host offers \(from.host):\(port)")
        dial(SocketAddress(ip: from.ip, port: port))
    }

    private func dial(_ address: SocketAddress) {
        host = address
        enter(.connecting)
        dialToken += 1
        let token = dialToken
        let timeout = options.connectTimeout
        let local = localAddress
        DispatchQueue.global().async { [weak self] in
            let result = Result { try tcpConnect(address, from: local, timeout: timeout) }
            guard let self else { return }
            self.q.async { self.dialed(result, token: token) }
        }
    }

    private func dialed(_ result: Result<Int32, Error>, token: Int) {
        guard token == dialToken, state == .connecting, let s = stored else {
            if case .success(let fd) = result { Sock.closeDescriptor(fd) }
            return
        }
        switch result {
        case .failure(let error):
            log("wifi: dialling \(host?.description ?? "?") failed: \(error)")
            startSeeking(fresh: false)
        case .success(let fd):
            let conn = StreamConnection(fd: fd)
            let (ch, hello1) = SecureChannel.board(key: s.keyBytes, uid: linkUID)
            connection = conn
            channel = ch
            conn.onReceive = { [weak self, weak conn] bytes in
                guard let self, let conn else { return }
                self.q.async { self.tcpData(bytes, conn) }
            }
            conn.onClose = { [weak self, weak conn] error in
                guard let self, let conn else { return }
                self.q.async { self.tcpClosed(error, conn) }
            }
            conn.start()
            conn.write(hello1)
            enter(.handshake)
        }
    }

    private func tcpData(_ bytes: [UInt8], _ conn: StreamConnection) {
        guard conn === connection, let ch = channel, !frozen else { return }
        let out = ch.push(bytes)
        if !out.send.isEmpty { conn.write(out.send) }
        if let f = ch.failure {
            lastError = WirelessBoard.errorCode(f)
            log("wifi: link failed: \(f)")
            if f == .unknownBoard || f == .authentication || WirelessBoard.isVersionMismatch(f) {
                dropLink()
                enter(.rejected)
            } else {
                if state == .online { drops += 1 }
                lost(fresh: true)
            }
            return
        }
        if state == .handshake, ch.state == .open {
            connects += 1
            lastError = 0
            lastRx = clock()
            onlineAt = lastRx
            if var s = stored, let h = host, s.lastHost != h.host || s.lastPort != h.port {
                s.lastHost = h.host
                s.lastPort = h.port
                stored = s
                save()
            }
            enter(.online)
            log("wifi: online with \(host?.description ?? "?")")
        }
        if !out.delivered.isEmpty {
            lastRx = clock()
            board.receive(out.delivered)
        }
    }

    private func tcpClosed(_ error: Error?, _ conn: StreamConnection) {
        guard conn === connection else { return }
        log("wifi: connection closed\(error.map { ": \($0)" } ?? "")")
        connection = nil
        channel = nil
        if state == .online { drops += 1 }
        let wasDialling = state == .connecting
        lost(fresh: !wasDialling)
    }

    static func errorCode(_ f: SecureChannel.Failure) -> UInt8 {
        switch f {
        case .protocolError: return 1
        case .unknownBoard: return 2
        case .refused: return 3
        case .authentication: return 4
        case .badRecord: return 5
        // 6 is the board's "crypto failed"; Swift traps on that instead.
        case .versionMismatch: return 7
        }
    }

    static func isVersionMismatch(_ f: SecureChannel.Failure) -> Bool {
        if case .versionMismatch = f { return true }
        return false
    }

    // MARK: - Bytes from the board model

    /// Board output goes to the host that is talking: USB while it is
    /// active, else the wireless link, else USB (boot text, idle reports).
    private func fromBoard(_ data: Data) {
        // Called from inside VirtualBoard: on q while it handles host bytes,
        // on the caller's thread for injected touches.
        if DispatchQueue.getSpecific(key: WirelessBoard.onQueue) == ObjectIdentifier(self) {
            route(data)
        } else {
            q.async { [self] in route(data) }
        }
    }

    private func route(_ data: Data) {
        if frozen { return }
        if usbActive || state != .online || channel == nil {
            usbSend?(data)
        } else if let ch = channel, let conn = connection {
            conn.write(ch.seal(Array(data)))
        }
    }

    private static let onQueue = DispatchSpecificKey<ObjectIdentifier>()

    // MARK: - Setup messages (under the board's lock, on q)

    private func extensionPacket(_ type: UInt8, _ payload: [UInt8]) -> [Packet] {
        switch type {
        case MessageType.netJoin:
            guard feedingFromUSB else {
                log("wifi: NET_JOIN over the network refused (USB only)")
                return [.log(level: 1, text: "network settings can only be changed over USB")]
            }
            guard let join = WirelessJoin(payload: payload) else {
                return [.log(level: 2, text: "NET_JOIN rejected: malformed")]
            }
            stored = Stored(ssid: join.ssid, password: join.password, key: join.key.map { String(format: "%02x", $0) }.joined(),
                            port: join.port, hints: join.hints, lastHost: nil, lastPort: nil)
            board.extraInfoFlags = [.wireless, .wirelessConfigured]
            save()
            log("wifi: paired; network \(join.ssid)")
            q.async { [self] in reconfigure() }
            var st = statusLocked()
            st.configured = true
            st.ssid = join.ssid
            st.keyID = WirelessWire.keyID(join.key)
            st.state = .joining
            return [.log(level: 0, text: "network saved; joining \(join.ssid)"), st.packet]
        case MessageType.netForget:
            stored = nil
            board.extraInfoFlags = [.wireless]
            save()
            log("wifi: forgot the network")
            q.async { [self] in reconfigure() }
            var st = WirelessStatus()
            st.state = .off
            return [.log(level: 0, text: "network forgotten; Wi-Fi off"), st.packet]
        case MessageType.netQuery:
            return [statusLocked().packet]
        default:
            return []
        }
    }

    private func statusLocked() -> WirelessStatus {
        var st = WirelessStatus()
        st.state = state
        st.configured = stored != nil
        st.ssid = stored?.ssid ?? ""
        st.keyID = stored.map { WirelessWire.keyID($0.keyBytes) } ?? []
        st.rssi = radioUp ? -48 : 0
        st.address = radioUp ? options.address : ""
        if let host, [.connecting, .handshake, .online].contains(state) {
            st.hostAddress = host.host
            st.hostPort = host.port
        }
        st.lastError = lastError
        st.connects = connects
        st.drops = drops
        return st
    }
}
