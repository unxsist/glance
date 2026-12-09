import Foundation
import GlanceCore
import GlanceProtocol

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// glance-proto wifi-board: a stand-in for a board on Wi-Fi, as its own
// process, speaking the real wireless protocol over real sockets
// (docs/wireless.md, "A stand-in board"). glance-proto crypto: the line
// oracle firmware/host/crosscheck.py checks against OpenSSL.

enum WifiBoardTool {
    static let usage = """
    usage: glance-proto wifi-board [options]
      --uid HEX           the board's 12-hex-digit id (default: random, 02 prefix)
      --state FILE        where pairing is kept (like the board's flash); default: memory only
      --pty LINK          make a pseudo-terminal and link it at LINK: the board's USB cable (not on Windows).
                          Pair through it: glanced run --board LINK, then glancectl wifi setup
      --network NAME      a network the simulated radio can join (repeatable; default: any)
      --discover ADDR     where discovery queries go (repeatable; default 255.255.255.255).
                          Use 127.255.255.255 or this machine's address to stay off the LAN
      --address ADDR      the address the board reports as its own (default 127.0.0.1)
      --tap X,Y[@S]       tap at X,Y every S seconds (default 5) while online
      --stats S           print a status line every S seconds (default 2)
      --png FILE          write the screen to FILE as PNG with every status line
      --fast              short timeouts (tests)
    Signals: SIGUSR1 prints status now; SIGUSR2 pulls or plugs the USB cable.
    """

    static func run(_ args: inout [String]) -> Never {
        func opt(_ name: String) -> String? {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
            let v = args[i + 1]
            args.removeSubrange(i...i + 1)
            return v
        }
        func all(_ name: String) -> [String] {
            var out: [String] = []
            while let v = opt(name) { out.append(v) }
            return out
        }
        func flag(_ name: String) -> Bool {
            guard let i = args.firstIndex(of: name) else { return false }
            args.remove(at: i)
            return true
        }
        if flag("--help") || flag("-h") { print(usage); exit(0) }
        #if !os(Windows)
        signal(SIGPIPE, SIG_IGN)
        #endif
        let uidText = opt("--uid")
        let statePath = opt("--state")
        let ptyLink = opt("--pty")
        let networks = all("--network")
        let discover = all("--discover")
        let address = opt("--address")
        let tapText = opt("--tap")
        let statsEvery = Double(opt("--stats") ?? "2") ?? 2
        let pngPath = opt("--png")
        let fast = flag("--fast")
        if let unknown = args.first { FileHandle.standardError.write(Data("unknown argument \(unknown)\n\n\(usage)\n".utf8)); exit(2) }

        var uid: [UInt8]? = nil
        if let t = uidText {
            let b = stride(from: 0, to: t.count, by: 2).compactMap { UInt8(t.dropFirst($0).prefix(2), radix: 16) }
            guard b.count == 6 else { FileHandle.standardError.write(Data("--uid needs 12 hex digits\n".utf8)); exit(2) }
            uid = b
        }
        var o = WirelessBoard.Options()
        o.networks = networks
        if !discover.isEmpty { o.discoveryTargets = discover }
        if let address { o.address = address }
        if let statePath { o.statePath = URL(fileURLWithPath: (statePath as NSString).expandingTildeInPath) }
        if fast {
            o.joinDelay = 0.05; o.queryFast = 0.2; o.querySlow = 0.5; o.connectTimeout = 1
            o.handshakeTimeout = 1; o.silence = 3; o.rejectedRetry = 2; o.usbActiveWindow = 2
        }
        let board = VirtualBoard(uid: uid)
        let wb = WirelessBoard(board: board, options: o)
        let id = board.uid.map { String(format: "%02x", $0) }.joined()
        func say(_ s: String) {
            let stamp = String(format: "%.3f", ProcessInfo.processInfo.systemUptime)
            FileHandle.standardError.write(Data("\(stamp) [\(id)] \(s)\n".utf8))
        }
        wb.onLog = say

        // The USB cable: a pseudo-terminal.
        #if os(Windows)
        if ptyLink != nil {
            FileHandle.standardError.write(Data("--pty needs a pseudo-terminal, which Windows has not got; give the board its key with --state\n".utf8))
            exit(2)
        }
        #else
        var cable: Pty?
        if let ptyLink {
            do {
                let p = try Pty(link: ptyLink)
                p.onReceive = { wb.usbReceive($0) }
                wb.usbSend = { p.write($0) }
                cable = p
                say("usb: pseudo-terminal \(p.slavePath) linked at \(ptyLink)")
            } catch {
                say("usb: \(error)")
                exit(1)
            }
        }
        #endif

        // Counters for throughput: bytes from the host and frames shown.
        let meter = Meter()
        board.onChange = { meter.changed() }
        let observed = board.onSend
        board.onSend = { data in observed?(data) }

        wb.start()
        say("board \(id) started; firmware 0.3.0 (stand-in); \(wb.storedSettings == nil ? "not paired" : "paired")")

        var sources: [DispatchSourceProtocol] = []
        let statusTimer = DispatchSource.makeTimerSource(queue: .main)
        statusTimer.schedule(deadline: .now() + statsEvery, repeating: statsEvery)
        statusTimer.setEventHandler {
            report(wb, meter, say)
            if let pngPath { try? PNG.write(board.snapshot(), to: URL(fileURLWithPath: pngPath)) }
        }
        statusTimer.resume()
        sources.append(statusTimer)

        if let tapText {
            let parts = tapText.split(separator: "@")
            let xy = parts[0].split(separator: ",").compactMap { Int($0) }
            let every = parts.count > 1 ? Double(parts[1]) ?? 5 : 5
            if xy.count == 2 {
                let t = DispatchSource.makeTimerSource(queue: .main)
                t.schedule(deadline: .now() + every, repeating: every)
                t.setEventHandler {
                    guard wb.status.state == .online else { return }
                    wb.tap(Point(xy[0], xy[1]))
                    say("tap at \(xy[0]),\(xy[1])")
                }
                t.resume()
                sources.append(t)
            }
        }

        #if os(Windows)
        Win32.onConsoleStop { _ in
            report(wb, meter, say)
            wb.stop()
            exit(0)
        }
        withExtendedLifetime(sources) { dispatchMain() }
        #else
        signal(SIGUSR1, SIG_IGN)
        signal(SIGUSR2, SIG_IGN)
        let usr1 = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        usr1.setEventHandler { report(wb, meter, say) }
        usr1.resume()
        sources.append(usr1)
        let usr2 = DispatchSource.makeSignalSource(signal: SIGUSR2, queue: .main)
        usr2.setEventHandler {
            guard let p = cable else { return }
            p.connected.toggle()
            if p.connected {
                wb.usbSend = { p.write($0) }
                say("usb: cable plugged in")
            } else {
                wb.usbDetached()
                say("usb: cable pulled")
            }
        }
        usr2.resume()
        sources.append(usr2)
        for sig in [SIGINT, SIGTERM] {
            signal(sig, SIG_IGN)
            let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            s.setEventHandler {
                report(wb, meter, say)
                wb.stop()
                if let ptyLink { unlink(ptyLink) }
                exit(0)
            }
            s.resume()
            sources.append(s)
        }
        withExtendedLifetime((sources, cable)) { dispatchMain() }
        #endif
    }

    final class Meter: @unchecked Sendable {
        private let lock = NSLock()
        private var changes = 0
        func changed() { lock.withLock { changes += 1 } }
        var count: Int { lock.withLock { changes } }
    }

    private static var last: (t: Double, frames: Int, draws: Int, packets: Int) = (0, 0, 0, 0)

    static func report(_ wb: WirelessBoard, _ meter: Meter, _ say: (String) -> Void) {
        let s = wb.status
        let st = wb.board.stats
        let now = ProcessInfo.processInfo.systemUptime
        let dt = max(0.001, now - last.t)
        let fps = last.t == 0 ? 0 : Double(st.frames - last.frames) / dt
        last = (now, st.frames, st.draws, st.packets)
        var line = "wifi \(s.stateLabel)"
        if !s.hostAddress.isEmpty { line += " host \(s.hostAddress):\(s.hostPort)" }
        line += String(format: " | frames %d (%.1f/s) draws %d bad %d | connects %d drops %d", st.frames, fps, st.draws, st.badDraws, s.connects, s.drops)
        if let e = s.lastErrorText { line += " | last error: \(e)" }
        say(line)
    }
}

#if !os(Windows)
/// A pseudo-terminal: the master end is ours, the slave is what a host opens
/// as the board's serial port. The slave stays open here too, so the master
/// keeps working while no host has it open, and in raw mode.
final class Pty: @unchecked Sendable {
    let master: Int32
    let slave: Int32
    let slavePath: String
    var onReceive: ((Data) -> Void)?
    var connected = true
    private var source: DispatchSourceRead?

    init(link: String) throws {
        #if canImport(Darwin)
        master = posix_openpt(O_RDWR | O_NOCTTY)
        guard master >= 0, grantpt(master) == 0, unlockpt(master) == 0, let name = ptsname(master) else {
            throw POSIXError(.EIO)
        }
        slavePath = String(cString: name)
        #else
        // Glibc's Swift module hides posix_openpt and friends (they need
        // _XOPEN_SOURCE); do what they do.
        master = open("/dev/ptmx", O_RDWR | O_NOCTTY)
        var unlock: Int32 = 0
        var number: UInt32 = 0
        guard master >= 0, ioctl(master, 0x4004_5431 /* TIOCSPTLCK */, &unlock) == 0,
              ioctl(master, 0x8004_5430 /* TIOCGPTN */, &number) == 0 else {
            throw POSIXError(.EIO)
        }
        slavePath = "/dev/pts/\(number)"
        #endif
        slave = open(slavePath, O_RDWR | O_NOCTTY)
        var t = termios()
        tcgetattr(slave, &t)
        cfmakeraw(&t)
        tcsetattr(slave, TCSANOW, &t)
        let flags = fcntl(master, F_GETFL, 0)
        _ = fcntl(master, F_SETFL, flags | O_NONBLOCK)
        unlink(link)
        guard symlink(slavePath, link) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let fd = master
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "glance.pty"))
        src.setEventHandler { [weak self] in
            var buf = [UInt8](repeating: 0, count: 16384)
            let n = read(fd, &buf, buf.count)
            guard n > 0, let self, self.connected else { return }
            self.onReceive?(Data(buf[0..<n]))
        }
        src.resume()
        source = src
    }

    func write(_ data: Data) {
        guard connected else { return }
        data.withUnsafeBytes { b in
            var off = 0
            while off < b.count {
                let n = Glibc_write(master, b.baseAddress! + off, b.count - off)
                if n <= 0 { break } // nobody reading: bytes are lost, as on a UART
                off += n
            }
        }
    }
}

@inline(__always) private func Glibc_write(_ fd: Int32, _ p: UnsafeRawPointer, _ n: Int) -> Int { write(fd, p, n) }
#endif

/// `glance-proto crypto`: GlanceCrypto behind the line protocol that
/// `nettest crypto` speaks (firmware/host/nettest.c), for crosscheck.py.
enum CryptoOracle {
    /// One request per line on stdin, one answer per line on stdout:
    ///   hmac KEY DATA                  -> HMAC-SHA256
    ///   hkdf SALT IKM INFO LEN         -> HKDF-SHA256 output
    ///   seal KEY NONCE AAD PLAINTEXT   -> ciphertext and tag
    ///   open KEY NONCE AAD CIPHERTEXT TAG -> plaintext, or "refused"
    /// Bytes in hex, "-" for none.
    static func run() -> Never {
        func unhex(_ s: Substring) -> [UInt8] {
            s == "-" ? [] : stride(from: 0, to: s.count, by: 2).compactMap { UInt8(s.dropFirst($0).prefix(2), radix: 16) }
        }
        func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }
        if let reason = GlanceCrypto.unavailableReason {
            FileHandle.standardError.write(Data("glance-proto crypto: \(reason)\n".utf8))
            exit(1)
        }
        while let line = readLine() {
            let p = line.split(separator: " ")
            guard p.count >= 2 else { continue }
            var out = "?"
            switch p[0] {
            case "hmac" where p.count == 3:
                out = hex(GlanceCrypto.hmacSHA256(key: unhex(p[1]), unhex(p[2])))
            case "hkdf" where p.count == 5:
                out = hex(GlanceCrypto.hkdfSHA256(ikm: unhex(p[2]), salt: unhex(p[1]), info: unhex(p[3]), count: Int(p[4]) ?? 0))
            case "seal" where p.count == 5:
                let s = GlanceCrypto.seal(key: unhex(p[1]), nonce: unhex(p[2]), aad: unhex(p[3]), unhex(p[4]))
                out = hex(s.ciphertext) + hex(s.tag)
            case "open" where p.count == 6:
                let plain = GlanceCrypto.open(key: unhex(p[1]), nonce: unhex(p[2]), aad: unhex(p[3]), ciphertext: unhex(p[4]), tag: unhex(p[5]))
                out = plain.map(hex) ?? "refused"
            default: break
            }
            print(out)
            fflush(stdout)
        }
        exit(0)
    }
}
