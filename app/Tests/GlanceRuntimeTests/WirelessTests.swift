import Foundation
import GlanceCore
import GlanceProtocol
import GlanceSerial
import XCTest

@testable import GlanceRuntime

#if os(Windows)
final class WirelessEngineTests: XCTestCase {
    func testNotOnWindows() throws {
        throw XCTSkip("needs a stand-in board on a pseudo-terminal (its USB cable), which Windows has not got")
    }
}

final class PairingStoreTests: XCTestCase {
    /// The keys file is never readable by other users, not even for a moment
    /// while it is being written, in a folder whose files everyone may read.
    func testTheKeysFileIsNeverReadableByOthersWhileWritten() throws {
        let dir = temporaryDirectory("glance-keys")
        defer { try? FileManager.default.removeItem(at: dir) }
        try icacls(dir.path, "/grant", "*S-1-1-0:(OI)(CI)R")
        let store = PairingStore(url: dir.appendingPathComponent("wireless-keys.json"))
        let watching = Locked(true)
        let exposed = Locked<[String]>([])
        let watcher = Thread {
            while watching.current {
                for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
                    if let why = Win32.othersMayRead(dir.appendingPathComponent(name).path) {
                        exposed.mutate { $0.append("\(name) \(why)") }
                    }
                }
            }
        }
        watcher.start()
        for i in 0..<150 { _ = store.newKey(for: String(format: "02770000%04x", i), ssid: "ExampleNet") }
        watching.mutate { $0 = false }
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(exposed.current.prefix(3), [], "seen readable by others")
        XCTAssertNil(Win32.othersMayRead(store.url.path))
        XCTAssertEqual(PairingStore(url: store.url).boardIDs.count, 150)
    }

    /// A keys file that others can read (copied, restored from a backup) is
    /// made private again when it is loaded.
    func testAKeysFileOthersCanReadIsMadePrivateAgain() throws {
        let dir = temporaryDirectory("glance-keys")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("wireless-keys.json")
        _ = PairingStore(url: url).newKey(for: "027700000001", ssid: "ExampleNet")
        try icacls(url.path, "/grant", "*S-1-1-0:(R)")
        XCTAssertEqual(Win32.othersMayRead(url.path), "readable by everyone")
        XCTAssertEqual(PairingStore(url: url).boardIDs, ["027700000001"])
        XCTAssertNil(Win32.othersMayRead(url.path))
    }
}
#else
#if canImport(Glibc)
import Glibc
private let testSendFlags = Int32(MSG_NOSIGNAL)
#elseif canImport(Darwin)
import Darwin
/// No MSG_NOSIGNAL on Darwin; the engine ignores SIGPIPE.
private let testSendFlags: Int32 = 0
#endif

/// A stand-in wireless board with a USB cable (a pseudo-terminal the engine
/// opens as a serial port) and real sockets for Wi-Fi.
final class WirelessTestBoard {
    let wireless: WirelessBoard
    private let lock = NSLock()
    private var pty: PseudoTerminal?
    private var generation = 0

    init(uid: [UInt8], state: URL?, address: String = "127.0.0.1", bind: Bool = false, configure: (inout WirelessBoard.Options) -> Void = { _ in }) {
        var o = WirelessBoard.Options()
        o.discoveryTargets = ["127.255.255.255"]
        o.statePath = state
        o.address = address
        o.bindToAddress = bind
        o.joinDelay = 0.05
        o.queryFast = 0.2
        o.querySlow = 0.5
        o.connectTimeout = 1
        o.handshakeTimeout = 1.5
        o.silence = 4
        o.rejectedRetry = 1.5
        o.usbActiveWindow = 1.5
        configure(&o)
        wireless = WirelessBoard(board: VirtualBoard(uid: uid), options: o)
    }

    var board: VirtualBoard { wireless.board }
    var id: String { board.uid.map { String(format: "%02x", $0) }.joined() }
    var path: String? { lock.withLock { pty?.slavePath } }
    var state: WirelessStatus.State { wireless.status.state }

    func start() { wireless.start() }

    /// Plugs a fresh cable in (a new pty, like a new /dev node).
    func plug() throws {
        let p = try PseudoTerminal()
        let gen: Int = lock.withLock {
            pty = p
            generation += 1
            return generation
        }
        wireless.usbSend = { [weak p] data in p?.write(data) }
        let t = Thread { [weak self] in
            while let self, self.lock.withLock({ self.generation == gen }) {
                guard let data = p.read(timeout: 0.02) else { break }
                if !data.isEmpty { self.wireless.usbReceive(data) }
            }
        }
        t.start()
    }

    /// Pulls the cable: the host reads EIO, the board hears nothing more.
    func unplug() {
        let p: PseudoTerminal? = lock.withLock {
            generation += 1
            defer { pty = nil }
            return pty
        }
        Thread.sleep(forTimeInterval: 0.05)
        wireless.usbDetached()
        p?.closeMaster()
    }

    func stop() {
        unplug()
        wireless.stop()
    }
}

final class WirelessEngineTests: XCTestCase {
    var dir: URL!
    var engines: [GlanceEngine] = []
    /// The engine's port lister reads this list on the engine's own queue
    /// while the test adds boards: every access goes through the lock.
    let boardList = Locked<[WirelessTestBoard]>([])
    var boards: [WirelessTestBoard] { boardList.current }
    let logs = Locked<[String]>([])

    override func setUp() {
        dir = temporaryDirectory("glance-wireless")
    }

    override func tearDown() {
        if testRun?.hasSucceeded == false { print(logs.current.joined(separator: "\n")) }
        boards.forEach { $0.stop() }
        engines.forEach { $0.stop() }
        boardList.mutate { $0 = [] }
        engines = []
        try? FileManager.default.removeItem(at: dir)
    }

    /// A port nothing listens on right now (TCP and UDP use the same number).
    func freePort() throws -> UInt16 {
        let l = try TCPListener(bind: SocketAddress(ip: 0x7F00_0001, port: 0))
        return l.address.port
    }

    func board(_ last: UInt8, address: String = "127.0.0.1", bind: Bool = false,
               configure: (inout WirelessBoard.Options) -> Void = { _ in }) -> WirelessTestBoard {
        let b = WirelessTestBoard(uid: [0x02, 0x77, 0, 0, 0, last], state: dir.appendingPathComponent("board-\(last).json"),
                                  address: address, bind: bind, configure: configure)
        b.wireless.onLog = { [logs] line in logs.mutate { $0.append("[board \(last)] \(line)") } }
        boardList.mutate { $0.append(b) }
        return b
    }

    /// An engine with serial ports from the test boards' cables and the
    /// wireless host on `port`.
    func engine(port: UInt16, deadAfter: Double = 8, bind: String = "0.0.0.0") throws -> GlanceEngine {
        let config: [String: Any] = ["wireless": ["port": Int(port), "deadAfter": deadAfter, "bind": bind]]
        let url = dir.appendingPathComponent("config.json")
        if !FileManager.default.fileExists(atPath: url.path) {
            try JSONSerialization.data(withJSONObject: config).write(to: url)
        }
        var o = testOptions(dir)
        o.serial = true
        o.portScanInterval = 0.1
        o.logInput = true
        o.portLister = { [weak self] in
            (self?.boards ?? [WirelessTestBoard]()).compactMap { b in
                b.path.map { SerialDevice(path: $0, usb: USBIdentity(vendorID: 0x1a86, productID: 0x7523)) }
            }
        }
        o.log = { [logs] line in logs.mutate { $0.append(line) } }
        let e = GlanceEngine(options: o)
        e.start()
        engines.append(e)
        return e
    }

    func pair(_ e: GlanceEngine, _ b: WirelessTestBoard, ssid: String = "ExampleNet") throws {
        XCTAssertTrue(eventually { e.board(b.id)?.status == .live },
                      "the board is live over USB: \(e.boards.map { "\($0.id) \($0.status)" }); log: \(logs.current.suffix(30).joined(separator: " | "))")
        let result = Locked<Result<WirelessStatus, WirelessSetupError>?>(nil)
        e.setUpWireless(b.id, ssid: ssid, password: "example-pass", hints: ["127.0.0.1"]) { r in result.mutate { $0 = r } }
        XCTAssertTrue(eventually { result.current != nil })
        let st = try XCTUnwrap(result.current).get()
        XCTAssertTrue(st.configured)
        XCTAssertEqual(st.ssid, ssid)
    }

    func isOnWiFi(_ e: GlanceEngine, _ b: WirelessTestBoard) -> Bool {
        guard let info = e.board(b.id), info.status == .live, case .wireless = info.kind else { return false }
        return true
    }

    func framesMatch(_ e: GlanceEngine, _ b: WirelessTestBoard) -> Bool {
        eventually { !b.board.isIdle && b.board.framebuffer == e.frame(of: b.id)?.rgb565 }
    }

    // MARK: - Pairing and moving between USB and Wi-Fi

    func testPairOverUSBThenRunOverWiFiAndBack() throws {
        let e = try engine(port: try freePort())
        let b = board(1)
        try b.plug()
        b.start()
        try pair(e, b)
        XCTAssertTrue(e.wirelessHostStatus.running)
        XCTAssertEqual(e.wirelessHostStatus.pairedBoards, [b.id])
        XCTAssertTrue(eventually { b.state == .standby }, "Wi-Fi waits while USB talks: \(b.state)")
        // The password never comes back.
        let info = try XCTUnwrap(e.wirelessInfo(b.id))
        XCTAssertEqual(info.status?.ssid, "ExampleNet")
        XCTAssertTrue(info.pairedHere)
        XCTAssertEqual(info.keyMatches, true)

        b.unplug()
        XCTAssertTrue(eventually { self.isOnWiFi(e, b) }, "over Wi-Fi: \(String(describing: e.board(b.id)))")
        XCTAssertTrue(framesMatch(e, b), "frames reach the board over Wi-Fi")
        XCTAssertEqual(e.boards.filter { $0.id == b.id }.count, 1)

        // Taps come back.
        b.wireless.tap(Point(160, 120))
        XCTAssertTrue(eventually { self.logs.current.contains { $0.contains("touch \(b.id) down at 160,120") } })

        // Back on USB: USB wins, Wi-Fi stands by, still one board.
        try b.plug()
        XCTAssertTrue(eventually {
            if case .serial = e.board(b.id)?.kind, e.board(b.id)?.status == .live { return true }
            return false
        }, "back on USB: \(String(describing: e.board(b.id)))")
        XCTAssertTrue(eventually { b.state == .standby })
        XCTAssertEqual(e.boards.filter { $0.id == b.id }.count, 1)
        XCTAssertTrue(framesMatch(e, b))

        // And off again.
        b.unplug()
        XCTAssertTrue(eventually { self.isOnWiFi(e, b) })
        XCTAssertTrue(framesMatch(e, b))
    }

    func testForgetOverWiFiTurnsTheRadioOffAndDropsTheKey() throws {
        let e = try engine(port: try freePort())
        let b = board(2)
        try b.plug()
        b.start()
        try pair(e, b)
        b.unplug()
        XCTAssertTrue(eventually { self.isOnWiFi(e, b) })
        let result = Locked<Result<WirelessStatus, WirelessSetupError>?>(nil)
        e.forgetWireless(b.id) { r in result.mutate { $0 = r } }
        XCTAssertTrue(eventually { result.current != nil })
        XCTAssertFalse(try XCTUnwrap(result.current).get().configured)
        XCTAssertTrue(eventually { b.state == .off })
        XCTAssertNil(b.wireless.storedSettings)
        XCTAssertEqual(e.wirelessHostStatus.pairedBoards, [])
        XCTAssertTrue(eventually { !self.isOnWiFi(e, b) }, "the link opened with the forgotten key is closed")
    }

    func testUnpairingClosesTheLinkAndTheBoardCannotComeBack() throws {
        let e = try engine(port: try freePort())
        let b = board(12)
        try b.plug()
        b.start()
        try pair(e, b)
        b.unplug()
        XCTAssertTrue(eventually { self.isOnWiFi(e, b) })
        e.unpairWireless(b.id)
        XCTAssertTrue(eventually { !self.isOnWiFi(e, b) }, "closed at once, not when the board next reconnects")
        XCTAssertTrue(eventually { b.state == .rejected }, "the board is turned away from then on: \(b.state)")
        XCTAssertEqual(e.wirelessHostStatus.pairedBoards, [])
        XCTAssertFalse(isOnWiFi(e, b))
    }

    /// A board of another link version is answered with this host's
    /// version, and the log says which side to update.
    func testABoardOfAnotherLinkVersionIsToldWhichSideToUpdate() throws {
        let port = try freePort()
        let e = try engine(port: port)
        let b = board(13, address: "127.0.0.13", bind: true)
        try b.plug()
        b.start()
        try pair(e, b)
        let host = SocketAddress(ip: 0x7F00_0001, port: port)
        let (_, hello1) = SecureChannel.board(key: [UInt8](repeating: 9, count: 32), uid: b.board.uid)
        for (i, version) in [UInt8(2), 0].enumerated() {
            let fd = try tcpConnect(host, from: SocketAddress(ip: 0x7F00_0030 + UInt32(i), port: 0), timeout: 1)
            defer { close(fd) }
            var other = hello1
            other[4] = version
            _ = other.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, testSendFlags) }
            var reply = [UInt8](repeating: 0, count: 64), got = 0
            let deadline = Date().addingTimeInterval(3)
            while got < WirelessWire.hello2Size, Date() < deadline {
                var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                guard poll(&p, 1, 100) > 0 else { continue }
                let n = reply.withUnsafeMutableBytes { recv(fd, $0.baseAddress! + got, $0.count - got, 0) }
                if n <= 0 { break }
                got += n
            }
            XCTAssertEqual(Array(reply.prefix(got)),
                           Array("GLNK".utf8) + [WirelessWire.version, WirelessWire.statusVersion] + [UInt8](repeating: 0, count: 32))
        }
        XCTAssertTrue(eventually { self.logs.current.contains { $0.contains("speaks Wi-Fi link version 2, this Glance 1: update Glance on this computer") } })
        XCTAssertTrue(eventually { self.logs.current.contains { $0.contains("speaks Wi-Fi link version 0, this Glance 1: update the board's firmware over USB") } })
        // The paired board is not affected.
        b.unplug()
        XCTAssertTrue(eventually { self.isOnWiFi(e, b) })
    }

    // MARK: - Trust

    func testWrongSecretAndImpostorAreRefusedWhileTheRealBoardStaysOnline() throws {
        let port = try freePort()
        let e = try engine(port: port)
        let real = board(3, address: "127.0.0.3", bind: true)
        try real.plug()
        real.start()
        try pair(e, real)
        real.unplug()
        XCTAssertTrue(eventually { self.isOnWiFi(e, real) })

        // Same id, a key of its own (it saw the id on the network).
        let impostorState = dir.appendingPathComponent("impostor.json")
        let stored = WirelessBoard.Stored(ssid: "ExampleNet", password: "", key: [UInt8](repeating: 0x42, count: 32), port: port,
                                          hints: ["127.0.0.1"], lastHost: "127.0.0.1", lastPort: port)
        try JSONEncoder().encode(stored).write(to: impostorState)
        let impostor = WirelessTestBoard(uid: real.board.uid, state: impostorState, address: "127.0.0.4", bind: true)
        boardList.mutate { $0.append(impostor) }
        impostor.start()
        XCTAssertTrue(eventually { impostor.state == .rejected }, "impostor: \(impostor.state)")
        XCTAssertGreaterThan(e.wirelessHostStatus.stats.failedHandshakes, 0)
        XCTAssertTrue(isOnWiFi(e, real), "the real board keeps its link")
        if case .wireless(let a) = e.board(real.id)?.kind { XCTAssertEqual(a, "127.0.0.3") }
        XCTAssertTrue(framesMatch(e, real))
        XCTAssertEqual(e.boards.filter { $0.id == real.id }.count, 1)

        // A board this host never paired.
        let strangerState = dir.appendingPathComponent("stranger.json")
        let s2 = WirelessBoard.Stored(ssid: "ExampleNet", password: "", key: [UInt8](repeating: 0x43, count: 32), port: port,
                                      hints: ["127.0.0.1"], lastHost: "127.0.0.1", lastPort: port)
        try JSONEncoder().encode(s2).write(to: strangerState)
        let stranger = WirelessTestBoard(uid: [0x02, 0x99, 0, 0, 0, 9], state: strangerState, address: "127.0.0.5", bind: true)
        boardList.mutate { $0.append(stranger) }
        stranger.start()
        XCTAssertTrue(eventually { stranger.state == .rejected })
        XCTAssertNil(e.board(stranger.id), "an unpaired board does not appear")
    }

    /// A board that holds one pairing key (its own, read out of its flash,
    /// or a lent board's) must not be able to pose as another board: its
    /// identity is the id it proved in the handshake, not the id its INFO
    /// packet claims.
    func testAKeyForOneBoardCannotPoseAsAnother() throws {
        let port = try freePort()
        let e = try engine(port: port)
        let a = board(0x0A, address: "127.0.0.10", bind: true)
        let b = board(0x0B, address: "127.0.0.11", bind: true)
        for x in [a, b] {
            try x.plug()
            x.start()
            try pair(e, x)
            x.unplug()
        }
        XCTAssertTrue(eventually { self.isOnWiFi(e, b) })
        let stolen = try XCTUnwrap(a.wireless.storedSettings)
        a.stop()

        // A's key, A's id in the handshake, B's id in INFO.
        let state = dir.appendingPathComponent("hostile.json")
        var s = stolen
        s.lastHost = "127.0.0.1"
        s.lastPort = port
        try JSONEncoder().encode(s).write(to: state)
        let hostile = WirelessTestBoard(uid: b.board.uid, state: state, address: "127.0.0.66", bind: true) { o in
            o.linkUID = a.board.uid
        }
        boardList.mutate { $0.append(hostile) }
        hostile.start()
        XCTAssertTrue(eventually { self.logs.current.contains { $0.contains("claims to be board \(b.id)") } },
                      "the engine notices the mismatch")
        Thread.sleep(forTimeInterval: 1)
        if case .wireless(let addr) = e.board(b.id)?.kind {
            XCTAssertEqual(addr, "127.0.0.11", "B keeps its own link")
        } else {
            XCTFail("B is no longer on Wi-Fi: \(String(describing: e.board(b.id)))")
        }
        XCTAssertTrue(isOnWiFi(e, b))
        XCTAssertTrue(framesMatch(e, b))
    }

    func testRecordedSessionsCannotBeReplayedOrReordered() throws {
        // A proxy between board and host records what the board sends.
        let port = try freePort()
        let e = try engine(port: port)
        let proxy = try RecordingProxy(to: SocketAddress(ip: 0x7F00_0001, port: port))
        let b = board(4) { o in o.discoveryTargets = [] }
        try b.plug()
        b.start()
        try pair(e, b)
        // Point the board at the proxy: as if the host were last seen there.
        b.stop()
        var st = try XCTUnwrap(JSONDecoder().decode(WirelessBoard.Stored.self, from: Data(contentsOf: dir.appendingPathComponent("board-4.json"))))
        st.lastHost = "127.0.0.1"
        st.lastPort = proxy.port
        st.hints = []
        try JSONEncoder().encode(st).write(to: dir.appendingPathComponent("board-4.json"))
        let again = board(4) { o in o.discoveryTargets = [] }
        again.start()
        XCTAssertTrue(eventually { self.isOnWiFi(e, again) }, "online through the proxy")
        XCTAssertTrue(framesMatch(e, again))
        again.wireless.tap(Point(10, 10))
        XCTAssertTrue(eventually { proxy.recorded.count > 200 })
        let recorded = proxy.recorded
        let handshakesBefore = e.wirelessHostStatus.stats.handshakes

        // Replay the whole recording on a new connection: HELLO1 is fine,
        // FINISH was made for another host nonce.
        let replay = try tcpConnect(SocketAddress(ip: 0x7F00_0001, port: port), timeout: 2)
        _ = recorded.withUnsafeBytes { send(replay, $0.baseAddress, $0.count, 0) }
        XCTAssertTrue(eventually { readsEOF(replay) }, "the host hangs up on a replay")
        close(replay)
        XCTAssertEqual(e.wirelessHostStatus.stats.handshakes, handshakesBefore)

        // Reorder inside the live session: the proxy swaps two records.
        XCTAssertFalse(proxy.upstreamClosed)
        proxy.swapNextTwoRecords()
        again.wireless.tap(Point(20, 20))
        again.wireless.tap(Point(30, 30))
        XCTAssertTrue(eventually { proxy.upstreamClosed }, "the host drops the link on a reordered record")
        XCTAssertFalse(logs.current.contains { $0.contains("touch \(again.id) down at 30,30") }, "the swapped tap never arrived")
        XCTAssertTrue(eventually(timeout: 15) { self.isOnWiFi(e, again) }, "and the board comes back")
    }

    // MARK: - Restarts, address changes, stalls

    func testReconnectsAfterHostAndBoardRestart() throws {
        let port = try freePort()
        var e = try engine(port: port)
        let b = board(5)
        try b.plug()
        b.start()
        try pair(e, b)
        b.unplug()
        XCTAssertTrue(eventually { self.isOnWiFi(e, b) })

        // Host restart: same config folder, same keys.
        e.stop()
        engines.removeAll()
        e = try engine(port: port)
        XCTAssertTrue(eventually(timeout: 15) { self.isOnWiFi(e, b) }, "back after the host restarted")
        XCTAssertTrue(framesMatch(e, b))

        // Board restart (power cycle): the pairing was in its flash.
        b.stop()
        let again = board(5)
        again.start()
        XCTAssertTrue(eventually(timeout: 15) { self.isOnWiFi(e, again) }, "back after the board restarted")
        XCTAssertTrue(framesMatch(e, again))
        XCTAssertEqual(e.boards.filter { $0.id == again.id }.count, 1)
    }

    func testFindsTheHostAgainAfterItsAddressChanged() throws {
        #if os(macOS)
        // Rediscovery here goes by broadcast on 127.255.255.255; macOS's
        // loopback interface carries no broadcasts.
        throw XCTSkip("no broadcast on the macOS loopback interface")
        #endif
        // The host listens on 127.0.0.1 only; the board remembers it at
        // 127.0.0.7 (where nothing answers now) and must rediscover it.
        let port = try freePort()
        let e = try engine(port: port, bind: "127.0.0.1")
        let b = board(6)
        try b.plug()
        b.start()
        try pair(e, b)
        b.stop()
        let url = dir.appendingPathComponent("board-6.json")
        var st = try JSONDecoder().decode(WirelessBoard.Stored.self, from: Data(contentsOf: url))
        st.lastHost = "127.0.0.7"
        st.lastPort = port
        st.hints = ["127.0.0.8"]
        try JSONEncoder().encode(st).write(to: url)
        let moved = board(6)
        moved.start()
        XCTAssertTrue(eventually(timeout: 15) { self.isOnWiFi(e, moved) }, "found by broadcast: \(moved.state)")
        XCTAssertGreaterThan(e.wirelessHostStatus.stats.offers, 0)
        XCTAssertEqual(moved.wireless.storedSettings?.lastHost, "127.0.0.1", "the new address is remembered")
    }

    func testAStalledBoardIsDroppedWithoutHoldingUpTheOthers() throws {
        let e = try engine(port: try freePort(), deadAfter: 2)
        let stuck = board(7, address: "127.0.0.17", bind: true)
        let fine = board(8, address: "127.0.0.18", bind: true)
        for b in [stuck, fine] {
            try b.plug()
            b.start()
            try pair(e, b)
            b.unplug()
        }
        XCTAssertTrue(eventually { self.isOnWiFi(e, stuck) && self.isOnWiFi(e, fine) })
        e.showPage(fine.id, page: "clock")
        stuck.wireless.freeze()  // power gone: no FIN, nothing read, nothing sent
        let before = fine.board.stats.frames
        XCTAssertTrue(eventually(timeout: 8) { e.board(stuck.id)?.status != .live }, "the host notices the stall")
        XCTAssertTrue(eventually { fine.board.stats.frames > before + 2 }, "the other board kept getting frames")
        XCTAssertTrue(isOnWiFi(e, fine))
    }

    /// Anyone on the network sees a board's queries (they are broadcast) and
    /// can send copies from their own address. Those copies must not use up
    /// the offers meant for the board itself.
    func testReplayedQueriesDoNotStarveTheBoardOfOffers() throws {
        let port = try freePort()
        let e = try engine(port: port)
        let b = board(13, address: "127.0.0.13", bind: true)
        try b.plug()
        b.start()
        try pair(e, b)
        let hex = try XCTUnwrap(b.wireless.storedSettings).key
        let key = stride(from: 0, to: hex.count, by: 2).compactMap { UInt8(hex.dropFirst($0).prefix(2), radix: 16) }
        // A query as overheard on the network: the board's id and key id, a nonce from earlier.
        let overheard = WirelessWire.Query(uid: b.board.uid, nonce: [UInt8](repeating: 7, count: 8), keyID: WirelessWire.keyID(key)).bytes
        let udp = try UDPSocket(bind: SocketAddress(ip: 0x7F00_0043, port: 0))
        let host = SocketAddress(ip: 0x7F00_0001, port: port)
        let flooding = Locked(true)
        let t = Thread {
            while flooding.current {
                udp.send(overheard, to: host)
                while udp.receive() != nil {}
                usleep(500)
            }
        }
        t.start()
        defer { flooding.mutate { $0 = false } }
        b.unplug()
        XCTAssertTrue(eventually(timeout: 15) { self.isOnWiFi(e, b) }, "the board still finds the host: \(b.state)")
    }

    // MARK: - Malformed input on the listening sockets

    func testGarbageOnTheListeningSocketsHarmsNothing() throws {
        let port = try freePort()
        let e = try engine(port: port)
        let b = board(10, address: "127.0.0.10", bind: true)
        try b.plug()
        b.start()
        try pair(e, b)
        XCTAssertTrue(e.wirelessHostStatus.running)
        var rng = SystemRandomNumberGenerator()
        let host = SocketAddress(ip: 0x7F00_0001, port: port)

        // UDP: random datagrams, truncated and altered queries.
        let udp = try UDPSocket(bind: SocketAddress(ip: 0x7F00_0014, port: 0))
        let query = WirelessWire.Query(uid: b.board.uid, nonce: [UInt8](repeating: 1, count: 8), keyID: [0, 0, 0, 0]).bytes
        for i in 0..<400 {
            var d: [UInt8]
            switch i % 4 {
            case 0: d = (0..<Int.random(in: 0..<600, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) }
            case 1: d = Array(query.prefix(Int.random(in: 0..<query.count, using: &rng)))
            case 2: d = query; d[Int.random(in: 0..<d.count, using: &rng)] ^= UInt8.random(in: 1...255, using: &rng)
            default: d = query + [0]
            }
            udp.send(d, to: host)
        }
        XCTAssertNil(udp.receive(), "nothing answers garbage")

        // TCP: random bytes, cut-off and altered HELLO1s, idle connections.
        let (_, hello1) = SecureChannel.board(key: [UInt8](repeating: 9, count: 32), uid: b.board.uid)
        var idle: [Int32] = []
        for i in 0..<60 {
            guard let fd = try? tcpConnect(host, from: SocketAddress(ip: 0x7F00_0015 + UInt32(i % 8), port: 0), timeout: 1) else { continue }
            var d: [UInt8]
            switch i % 4 {
            case 0: d = (0..<Int.random(in: 1..<3000, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) }
            case 1: d = Array(hello1.prefix(Int.random(in: 1..<hello1.count, using: &rng)))
            case 2: d = hello1; d[Int.random(in: 0..<d.count, using: &rng)] ^= 0x10
            default: d = []
            }
            if !d.isEmpty { _ = d.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, testSendFlags) } }
            if i % 4 == 3 { idle.append(fd) } else { close(fd) }
        }
        XCTAssertTrue(e.wirelessHostStatus.running, "the host survived")

        // The real board still gets on, from its own address.
        b.unplug()
        XCTAssertTrue(eventually(timeout: 15) { self.isOnWiFi(e, b) }, "the real board still connects: \(b.state)")
        XCTAssertTrue(framesMatch(e, b))
        idle.forEach { close($0) }
    }
}

final class PairingStoreTests: XCTestCase {
    /// The keys file is never readable by other users, not even for a moment
    /// while it is being written (another local user polling the folder).
    func testTheKeysFileIsNeverWorldReadableWhileWritten() throws {
        let dir = temporaryDirectory("glance-keys")
        defer { try? FileManager.default.removeItem(at: dir) }
        chmod(dir.path, 0o755)  // a folder others can list, like ~/.config/glance
        let store = PairingStore(url: dir.appendingPathComponent("wireless-keys.json"))
        let watching = Locked(true)
        let exposed = Locked<[String]>([])
        let watcher = Thread {
            while watching.current {
                for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
                    var st = stat()
                    if stat(dir.appendingPathComponent(name).path, &st) == 0, st.st_mode & 0o077 != 0 {
                        exposed.mutate { $0.append("\(name) \(String(st.st_mode & 0o777, radix: 8))") }
                    }
                }
            }
        }
        watcher.start()
        for i in 0..<150 { _ = store.newKey(for: String(format: "02770000%04x", i), ssid: "ExampleNet") }
        watching.mutate { $0 = false }
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(exposed.current.prefix(3), [], "seen with group or other bits")
        XCTAssertEqual(PairingStore(url: store.url).boardIDs.count, 150)
    }

    /// A keys file that others can read (copied, restored from a backup) is
    /// made private again when it is loaded.
    func testAKeysFileOthersCanReadIsMadePrivateAgain() throws {
        let dir = temporaryDirectory("glance-keys")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("wireless-keys.json")
        _ = PairingStore(url: url).newKey(for: "027700000001", ssid: "ExampleNet")
        XCTAssertEqual(chmod(url.path, 0o644), 0)
        XCTAssertEqual(PairingStore(url: url).boardIDs, ["027700000001"])
        var st = stat()
        XCTAssertEqual(stat(url.path, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o600)
    }
}

/// True once the peer closed (or the socket broke).
private func readsEOF(_ fd: Int32) -> Bool {
    var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    guard poll(&p, 1, 50) > 0 else { return false }
    var buf = [UInt8](repeating: 0, count: 4096)
    let n = recv(fd, &buf, buf.count, Int32(MSG_DONTWAIT))
    return n == 0 || (n < 0 && errno != EAGAIN)
}

/// Forwards one TCP connection at a time to `to`, recording what the board
/// sends; can swap two records on the way.
final class RecordingProxy: @unchecked Sendable {
    let port: UInt16
    private let listener: TCPListener
    private let target: SocketAddress
    private let lock = NSLock()
    private var _recorded: [UInt8] = []
    private var swapPending = false
    private var _upstreamClosed = false
    private var running = true

    var recorded: [UInt8] { lock.withLock { _recorded } }
    var upstreamClosed: Bool { lock.withLock { _upstreamClosed } }

    init(to target: SocketAddress) throws {
        listener = try TCPListener(bind: SocketAddress(ip: 0x7F00_0001, port: 0))
        port = listener.address.port
        self.target = target
        let t = Thread { [self] in acceptLoop() }
        t.start()
    }

    deinit { lock.withLock { running = false } }

    func swapNextTwoRecords() { lock.withLock { swapPending = true } }

    private func acceptLoop() {
        while lock.withLock({ running }) {
            var p = pollfd(fd: listener.fd, events: Int16(POLLIN), revents: 0)
            guard poll(&p, 1, 100) > 0, let (fd, _) = listener.accept() else { continue }
            guard let up = try? tcpConnect(target, timeout: 2) else { close(fd); continue }
            lock.withLock {
                _recorded = []
                _upstreamClosed = false
            }
            Thread { [self] in pump(from: fd, to: up, record: true) }.start()
            Thread { [self] in pump(from: up, to: fd, record: false) }.start()
        }
    }

    private func blockingSend(_ fd: Int32, _ bytes: [UInt8]) {
        var off = 0
        while off < bytes.count {
            let n = bytes[off...].withUnsafeBytes { send(fd, $0.baseAddress, $0.count, testSendFlags) }
            if n > 0 { off += n } else if errno == EAGAIN || errno == EINTR {
                var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                _ = poll(&p, 1, 100)
            } else { return }
        }
    }

    private func pump(from: Int32, to: Int32, record: Bool) {
        var pending: [UInt8] = []   // board -> host bytes not yet split into records
        var held: [UInt8]? = nil    // a record held back for a swap
        var handshakeLeft = 32 + 16 // HELLO1 and FINISH pass untouched
        var buf = [UInt8](repeating: 0, count: 65536)
        while true {
            var p = pollfd(fd: from, events: Int16(POLLIN), revents: 0)
            if poll(&p, 1, 200) <= 0 { if !lock.withLock({ running }) { break }; continue }
            let n = recv(from, &buf, buf.count, 0)
            if n <= 0 { break }
            let chunk = Array(buf[0..<n])
            guard record else { blockingSend(to, chunk); continue }
            lock.withLock { _recorded += chunk }
            pending += chunk
            // Split into handshake bytes and records (u16 LE length + 16).
            var out: [UInt8] = []
            while true {
                if handshakeLeft > 0 {
                    let take = min(handshakeLeft, pending.count)
                    out += pending.prefix(take)
                    pending.removeFirst(take)
                    handshakeLeft -= take
                    if handshakeLeft > 0 { break }
                    continue
                }
                guard pending.count >= 2 else { break }
                let len = Int(pending[0]) | Int(pending[1]) << 8
                guard pending.count >= 2 + len + 16 else { break }
                let rec = Array(pending.prefix(2 + len + 16))
                pending.removeFirst(rec.count)
                if let h = held {
                    out += rec + h   // swapped
                    held = nil
                } else if lock.withLock({ swapPending }) {
                    lock.withLock { swapPending = false }
                    held = rec
                } else {
                    out += rec
                }
            }
            if !out.isEmpty { blockingSend(to, out) }
        }
        if record { lock.withLock { _upstreamClosed = true } }
        // Each pump closes the socket it reads; the other side only learns EOF.
        shutdown(to, Int32(SHUT_RDWR))
        close(from)
    }
}
#endif
