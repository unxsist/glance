import Foundation
import GlanceCore
import GlanceProtocol

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#elseif os(Windows)
import WinSDK
#endif

/// The pairing keys this host shares with its boards, one per board id, in
/// a JSON file of mode 0600 (docs/wireless.md, "Trust"). Thread-safe.
public final class PairingStore: @unchecked Sendable {
    public struct Entry: Equatable, Sendable {
        public var key: [UInt8]
        public var paired: Date
        public var ssid: String
    }

    public let url: URL
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    /// `$XDG_STATE_HOME/glance/wireless-keys.json` (`~/.local/state/glance/`),
    /// beside the deck approvals and outside the config folder, which people
    /// copy into dotfile repositories.
    public static var defaultURL: URL {
        let env = ProcessInfo.processInfo.environment
        #if os(Windows)
        return WindowsFolders.state(env).appendingPathComponent("wireless-keys.json")
        #else
        let base = env["XDG_STATE_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state")
        return base.appendingPathComponent("glance/wireless-keys.json")
        #endif
    }

    public init(url: URL) {
        self.url = url
        load()
    }

    public var isEmpty: Bool { lock.withLock { entries.isEmpty } }
    public var boardIDs: [String] { lock.withLock { Array(entries.keys).sorted() } }

    public func entry(_ boardID: String) -> Entry? { lock.withLock { entries[boardID] } }

    /// The key for a board, by its 6-byte uid.
    public func key(uid: [UInt8]) -> [UInt8]? {
        let id = uid.map { String(format: "%02x", $0) }.joined()
        return lock.withLock { entries[id]?.key }
    }

    /// Makes a new random key for a board, replacing any old one.
    public func newKey(for boardID: String, ssid: String) -> [UInt8] {
        let key = GlanceCrypto.secureRandomBytes(32)
        lock.withLock { entries[boardID] = Entry(key: key, paired: Date(), ssid: ssid) }
        save()
        return key
    }

    public func remove(_ boardID: String) {
        let removed = lock.withLock { entries.removeValue(forKey: boardID) != nil }
        if removed { save() }
    }

    private func load() {
        // A keys file others can read (copied around, restored from a
        // backup) is made private again before it is used.
        #if os(Windows)
        if FileManager.default.fileExists(atPath: url.path), Win32.othersMayRead(url.path) != nil {
            _ = Win32.makePrivate(url.path)
        }
        #else
        var st = stat()
        if lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_mode & 0o077 != 0 {
            _ = chmod(url.path, 0o600)
        }
        #endif
        guard let data = try? Data(contentsOf: url), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let boards = json["boards"] as? [String: Any] else { return }
        for (id, value) in boards {
            guard let o = value as? [String: Any], let hex = o["key"] as? String else { continue }
            let key = stride(from: 0, to: hex.count, by: 2).compactMap { UInt8(hex.dropFirst($0).prefix(2), radix: 16) }
            guard key.count == 32 else { continue }
            let paired = (o["paired"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? Date()
            entries[id] = Entry(key: key, paired: paired, ssid: o["ssid"] as? String ?? "")
        }
    }

    private func save() {
        let snapshot = lock.withLock { entries }
        var boards: [String: Any] = [:]
        for (id, e) in snapshot {
            boards[id] = ["key": e.key.map { String(format: "%02x", $0) }.joined(),
                          "paired": e.paired.timeIntervalSince1970.rounded(), "ssid": e.ssid]
        }
        let json: [String: Any] = ["version": 1, "boards": boards]
        guard let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) else { return }
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Written to a private temporary file, then renamed: never readable by
        // others, never half written. Created 0600 by open(2) itself:
        // FileManager.createFile creates the file with the umask's mode (0644)
        // and only then applies the attributes, so the key was readable by
        // other users for a moment.
        #if os(Windows)
        // The same on Windows: the temporary file has its private access
        // list from the moment it exists (whatever the folder allows), and
        // keeps it when it is moved over the old one.
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(Win32.currentProcess).tmp")
        _ = Win32.removeFile(tmp.path)
        guard Win32.createPrivateFile(tmp.path, data) == nil else {
            _ = Win32.removeFile(tmp.path)
            return
        }
        if Win32.replaceFile(tmp.path, with: url.path) != nil { _ = Win32.removeFile(tmp.path) }
        #else
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(getpid()).tmp")
        unlink(tmp.path)
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return }
        let ok = data.withUnsafeBytes { raw -> Bool in
            var off = 0
            while off < raw.count {
                let n = write(fd, raw.baseAddress! + off, raw.count - off)
                if n <= 0 { return false }
                off += n
            }
            return fsync(fd) == 0
        }
        close(fd)
        guard ok else { unlink(tmp.path); return }
        _ = rename(tmp.path, url.path)
        #endif
    }
}

/// Listens for boards on Wi-Fi (docs/wireless.md): answers discovery
/// queries from paired boards, accepts their TCP connections, runs the
/// handshake, and hands each authenticated link to `onBoard` as a
/// `SecureTransport`. One thread polls everything; nothing it does blocks on
/// a board, so a stalled or hostile peer cannot hold up the others.
public final class WirelessHost: @unchecked Sendable {
    public struct Options: Sendable {
        /// UDP discovery port and TCP listening port.
        public var port: UInt16 = WirelessWire.defaultPort
        /// Address to bind; "0.0.0.0" for every interface.
        public var bind = "0.0.0.0"
        /// A handshake not finished in this many seconds is dropped.
        public var handshakeTimeout = 5.0
        /// Connections still in their handshake, at most.
        public var maxPending = 16
        /// A link with no data from the board for this long is closed.
        public var deadAfter = 8.0
        /// Offers per second, at most, for one query (board, nonce, source).
        public var offersPerSecond = 4.0
        /// Offers per second, at most, in all.
        public var maxOffersPerSecond = 256
        public init() {}
    }

    public struct Stats: Sendable, Equatable {
        public var queries = 0
        public var offers = 0
        public var ignoredQueries = 0
        public var accepted = 0
        public var handshakes = 0
        public var failedHandshakes = 0
        public var refused = 0
    }

    public let options: Options
    public let store: PairingStore
    /// A board passed the handshake. Called on the host's thread.
    public var onBoard: ((SecureTransport, [UInt8], SocketAddress) -> Void)?
    public var log: ((String) -> Void)?
    private var finished: DispatchSemaphore?

    private let lock = NSLock()
    private var udp: UDPSocket?
    private var listener: TCPListener?
    private var running = false
    private var _stats = Stats()
    /// When each (board, nonce, source) was last answered. Keyed by all
    /// three, not by board: queries are broadcast, so anyone can send copies
    /// from elsewhere, and those must not use up the board's own offers.
    private var lastOffer: [String: Double] = [:]
    private var offerWindow = (start: -1e9, count: 0)
    private var quietUntil: [UInt32: (until: Double, strikes: Int)] = [:]
    private var loggedUnknown: [String: Double] = [:]
    private let clock: () -> Double

    private struct Pending {
        var fd: Int32
        var peer: SocketAddress
        var channel: SecureChannel
        var started: Double
    }

    public init(options: Options = Options(), store: PairingStore, clock: @escaping () -> Double = { Uptime.seconds }) {
        self.options = options
        self.store = store
        self.clock = clock
    }

    public var stats: Stats { lock.withLock { _stats } }
    public var isRunning: Bool { lock.withLock { running } }
    /// The TCP port actually bound (differs from the option when it was 0).
    public var port: UInt16? { lock.withLock { listener?.address.port } }

    public func start() throws {
        guard let bindAddress = SocketAddress(options.bind, port: options.port) else { throw SocketError.badAddress(options.bind) }
        let l = try TCPListener(bind: bindAddress)
        // Discovery binds every interface: broadcasts only reach a socket
        // bound to the wildcard address. Same port number as TCP.
        let u = try UDPSocket(bind: SocketAddress(ip: 0, port: l.address.port))
        lock.withLock {
            listener = l
            udp = u
            running = true
        }
        let done = DispatchSemaphore(value: 0)
        lock.withLock { finished = done }
        // The thread does not hold the sockets itself: once `loop` returns
        // and drops them, they are closed (deinit) before `done` fires.
        let t = Thread { [self] in
            loop()
            done.signal()
        }
        t.name = "glance.wireless.host"
        t.start()
    }

    /// Stops listening. Returns once the sockets are closed, so a new host
    /// (an engine restarted in the same process) can bind the port at once.
    public func stop() {
        let done: DispatchSemaphore? = lock.withLock {
            running = false
            defer { finished = nil }
            return finished
        }
        _ = done?.wait(timeout: .now() + 2)
    }

    // MARK: - Loop

    private func loop() {
        guard let (listener, udp) = lock.withLock({ () -> (TCPListener, UDPSocket)? in
            guard let l = self.listener, let u = self.udp else { return nil }
            return (l, u)
        }) else { return }
        var pending: [Pending] = []
        while lock.withLock({ running }) {
            #if os(Windows)
            var polls = ([listener.fd, udp.fd] + pending.map(\.fd)).map { (fd: $0, events: Int16(POLLRDNORM), revents: Int16(0)) }
            _ = WinSock.poll(&polls, 100)
            let revents = polls.map(\.revents)
            #else
            var fds = [pollfd(fd: listener.fd, events: Int16(POLLIN), revents: 0),
                       pollfd(fd: udp.fd, events: Int16(POLLIN), revents: 0)]
            fds += pending.map { pollfd(fd: $0.fd, events: Int16(POLLIN), revents: 0) }
            _ = poll(&fds, nfds_t(fds.count), 100)
            let revents = fds.map(\.revents)
            #endif
            let now = clock()
            if revents[1] != 0 {
                while let (bytes, from) = udp.receive() { datagram(bytes, from: from, udp: udp) }
            }
            if revents[0] != 0 {
                while let (fd, peer) = listener.accept() { accepted(fd, peer, now: now, into: &pending) }
            }
            var keep: [Pending] = []
            for (i, p) in pending.enumerated() {
                let rev = revents.count > i + 2 ? revents[i + 2] : 0
                if rev != 0 {
                    if let done = step(p, now: now) {
                        if done { continue } // handed off or closed
                    }
                }
                if now - p.started >= options.handshakeTimeout {
                    log?("wireless: \(p.peer.host) did not finish the handshake in time")
                    closeFD(p.fd)
                    continue
                }
                keep.append(p)
            }
            pending = keep
        }
        for p in pending { closeFD(p.fd) }
        lock.withLock {
            self.listener = nil
            self.udp = nil
        }
    }

    private func closeFD(_ fd: Int32) { _ = Glance_closeSocket(fd) }

    private func accepted(_ fd: Int32, _ peer: SocketAddress, now: Double, into pending: inout [Pending]) {
        lock.withLock { _stats.accepted += 1 }
        if let q = lock.withLock({ quietUntil[peer.ip] }), now < q.until {
            lock.withLock { _stats.refused += 1 }
            closeFD(fd)
            return
        }
        if pending.count >= options.maxPending {
            // Make room by dropping the oldest: a flood cannot lock boards out for long.
            closeFD(pending.removeFirst().fd)
        }
        let store = self.store
        let channel = SecureChannel.host { uid in store.key(uid: uid) }
        pending.append(Pending(fd: fd, peer: peer, channel: channel, started: now))
    }

    /// Reads what a handshaking connection sent. Returns true when it is
    /// finished (handed off or closed), false or nil to keep waiting.
    private func step(_ p: Pending, now: Double) -> Bool? {
        var buf = [UInt8](repeating: 0, count: 2048)
        #if os(Windows)
        let n = Int(buf.withUnsafeMutableBytes { recv(WinSock.socket(p.fd), $0.baseAddress!.assumingMemoryBound(to: CChar.self), Int32($0.count), 0) })
        let broken = n < 0 && WinSock.lastError != WSAEWOULDBLOCK
        #else
        let n = buf.withUnsafeMutableBytes { recv(p.fd, $0.baseAddress, $0.count, 0) }
        let broken = n < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR
        #endif
        if n == 0 || broken {
            closeFD(p.fd)
            return true
        }
        guard n > 0 else { return false }
        let out = p.channel.push(Array(buf[0..<n]))
        if !out.send.isEmpty {
            // At most 38 bytes into an empty socket buffer: this does not block.
            #if os(Windows)
            _ = out.send.withUnsafeBytes { send(WinSock.socket(p.fd), $0.baseAddress!.assumingMemoryBound(to: CChar.self), Int32($0.count), 0) }
            #else
            _ = out.send.withUnsafeBytes { send(p.fd, $0.baseAddress, $0.count, Int32(Glance_MSG_NOSIGNAL)) }
            #endif
        }
        if let failure = p.channel.failure {
            let id = p.channel.uid.map { String(format: "%02x", $0) }.joined()
            lock.withLock {
                _stats.failedHandshakes += 1
                // Back off this address: 2, 4, 8 ... 60 s.
                let strikes = (quietUntil[p.peer.ip]?.strikes ?? 0) + 1
                quietUntil[p.peer.ip] = (now + min(60, pow(2, Double(strikes))), strikes)
            }
            if failure == .unknownBoard {
                if now - (lock.withLock { loggedUnknown[id] } ?? -1e9) > 60 {
                    lock.withLock { loggedUnknown[id] = now }
                    log?("wireless: board \(id.isEmpty ? "?" : id) at \(p.peer.host) is not paired with this host")
                }
            } else if case .versionMismatch(let v) = failure {
                // The board retries every 30 s; say it once a minute.
                let slot = "version@\(p.peer.host)"
                if now - (lock.withLock { loggedUnknown[slot] } ?? -1e9) > 60 {
                    lock.withLock { loggedUnknown[slot] = now }
                    let fix = v < WirelessWire.version ? "update the board's firmware over USB" : "update Glance on this computer"
                    log?("wireless: the board at \(p.peer.host) speaks Wi-Fi link version \(v), this Glance \(WirelessWire.version): \(fix)")
                }
            } else {
                log?("wireless: handshake from \(p.peer.host) (claims \(id.isEmpty ? "?" : id)) failed: \(failure)")
            }
            closeFD(p.fd)
            return true
        }
        if p.channel.state == .open {
            lock.withLock {
                _stats.handshakes += 1
                quietUntil[p.peer.ip] = nil
            }
            let conn = StreamConnection(fd: p.fd)
            let transport = SecureTransport(connection: conn, channel: p.channel, leftover: out.delivered,
                                            deadAfter: options.deadAfter, clock: clock)
            if let onBoard { onBoard(transport, p.channel.uid, p.peer) } else { conn.close() }
            return true
        }
        return false
    }

    private func datagram(_ bytes: [UInt8], from: SocketAddress, udp: UDPSocket) {
        guard let q = WirelessWire.Query(bytes) else {
            lock.withLock { _stats.ignoredQueries += 1 }
            return
        }
        lock.withLock { _stats.queries += 1 }
        let id = q.uid.map { String(format: "%02x", $0) }.joined()
        guard let key = store.key(uid: q.uid) else {
            lock.withLock { _stats.ignoredQueries += 1 }
            return
        }
        guard WirelessWire.keyID(key) == q.keyID else {
            // Paired here once, but it holds another key now (paired with another host since).
            lock.withLock { _stats.ignoredQueries += 1 }
            let now = clock()
            if now - (lock.withLock { loggedUnknown[id] } ?? -1e9) > 60 {
                lock.withLock { loggedUnknown[id] = now }
                log?("wireless: board \(id) at \(from.host) holds a different pairing key; pair it again over USB")
            }
            return
        }
        let now = clock()
        let slot = id + q.nonce.map { String(format: "%02x", $0) }.joined() + "@\(from)"
        let tooSoon: Bool = lock.withLock {
            let gap = 1 / options.offersPerSecond
            if let last = lastOffer[slot], now - last < gap { return true }
            if now - offerWindow.start >= 1 { offerWindow = (now, 0) }
            guard offerWindow.count < options.maxOffersPerSecond else { return true }
            offerWindow.count += 1
            if lastOffer.count >= 4096 { lastOffer = lastOffer.filter { now - $0.value < gap } }
            lastOffer[slot] = now
            return false
        }
        guard !tooSoon, let port = lock.withLock({ listener?.address.port }) else { return }
        udp.send(WirelessWire.offer(key: key, uid: q.uid, nonce: q.nonce, port: port), to: from)
        lock.withLock { _stats.offers += 1 }
    }
}

#if os(Windows)
@inline(__always) private func Glance_closeSocket(_ fd: Int32) -> Int32 { closesocket(WinSock.socket(fd)) }
#else
@inline(__always) private func Glance_closeSocket(_ fd: Int32) -> Int32 { close(fd) }
#endif
#if canImport(Glibc)
private let Glance_MSG_NOSIGNAL = Int32(MSG_NOSIGNAL)
#else
private let Glance_MSG_NOSIGNAL: Int32 = 0
#endif
