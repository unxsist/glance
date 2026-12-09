import Foundation
import GlanceCockpit
import GlanceCore
import GlanceProtocol
import XCTest

@testable import GlanceRuntime

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

#if !os(Windows)
/// A pseudo-terminal pair: `SerialPort` opens `slavePath` as if it were a USB
/// serial device, and the test plays the board on `master`.
final class PseudoTerminal {
    private(set) var master: Int32
    let slavePath: String

    init() throws {
        #if canImport(Darwin)
        let fd = posix_openpt(O_RDWR | O_NOCTTY)
        guard fd >= 0, grantpt(fd) == 0, unlockpt(fd) == 0, let name = ptsname(fd) else { throw POSIXError(.ENODEV) }
        slavePath = String(cString: name)
        #else
        let fd = open("/dev/ptmx", O_RDWR | O_NOCTTY)
        var unlock: Int32 = 0
        var number: UInt32 = 0
        guard fd >= 0, ioctl(fd, 0x4004_5431 /* TIOCSPTLCK */, &unlock) == 0,
              ioctl(fd, 0x8004_5430 /* TIOCGPTN */, &number) == 0 else { throw POSIXError(.ENODEV) }
        slavePath = "/dev/pts/\(number)"
        #endif
        master = fd
        var tio = termios()
        tcgetattr(fd, &tio)
        cfmakeraw(&tio)
        tcsetattr(fd, TCSANOW, &tio)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    }

    deinit { closeMaster() }

    func closeMaster() {
        if master >= 0 {
            close(master)
            master = -1
        }
    }

    func write(_ data: Data) {
        let bytes = [UInt8](data)
        var offset = 0
        while offset < bytes.count, master >= 0 {
            let n = bytes[offset...].withUnsafeBufferPointer { Foundation.write(master, $0.baseAddress!, $0.count) }
            if n > 0 {
                offset += n
            } else if errno == EAGAIN || errno == EINTR {
                var p = pollfd(fd: master, events: Int16(POLLOUT), revents: 0)
                _ = poll(&p, 1, 100)
            } else {
                return
            }
        }
    }

    /// Whatever arrives within `timeout`; nil once the slave side is gone.
    func read(timeout: TimeInterval) -> Data? {
        guard master >= 0 else { return nil }
        var p = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
        if poll(&p, 1, Int32(timeout * 1000)) <= 0 { return Data() }
        var buffer = [UInt8](repeating: 0, count: 65536)
        let n = Foundation.read(master, &buffer, buffer.count)
        if n > 0 { return Data(buffer[0..<n]) }
        if n < 0 && (errno == EAGAIN || errno == EINTR || errno == EIO) { return Data() }
        return nil
    }
}

/// Plays a `VirtualBoard` on the far end of a pty: bytes from the host go to
/// the board, the board's replies go back, and the board ticks.
final class PTYBoard {
    let pty: PseudoTerminal
    let board: VirtualBoard
    private var thread: Thread?
    private let lock = NSLock()
    private var running = true

    init(uid: [UInt8]) throws {
        pty = try PseudoTerminal()
        board = VirtualBoard(uid: uid)
        board.onSend = { [weak self] data in self?.pty.write(data) }
        let t = Thread { [weak self] in
            var lastTick = Date()
            while let self, self.isRunning {
                if let data = self.pty.read(timeout: 0.02), !data.isEmpty { self.board.receive(data) }
                if Date().timeIntervalSince(lastTick) > 0.1 {
                    self.board.tick()
                    lastTick = Date()
                }
            }
        }
        t.start()
        thread = t
    }

    private var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    var path: String { pty.slavePath }

    /// Like pulling the cable: the master closes, the host side reads EIO.
    func unplug() {
        lock.lock()
        running = false
        lock.unlock()
        Thread.sleep(forTimeInterval: 0.05)
        board.onSend = nil
        pty.closeMaster()
    }
}
#endif

/// Waits for a condition, polling.
func eventually(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        Thread.sleep(forTimeInterval: 0.02)
    }
    return condition()
}

/// A thread-safe box for values collected in callbacks.
final class Locked<Value> {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    var current: Value { lock.lock(); defer { lock.unlock() }; return value }
    func mutate(_ body: (inout Value) -> Void) { lock.lock(); body(&value); lock.unlock() }
}

func temporaryDirectory(_ name: String = "glance-runtime") -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Engine options for tests: temp config, no serial, no server, no widgets.
func testOptions(_ dir: URL, cockpit: CockpitStore = CockpitStore()) -> GlanceEngine.Options {
    var o = GlanceEngine.Options()
    o.configURL = dir.appendingPathComponent("config.json")
    o.cockpit = cockpit
    o.system = nil
    o.serial = false
    o.controlServer = false
    o.controlConfigURL = nil
    o.widgets = false
    o.widgetFolder = dir.appendingPathComponent("widgets")
    return o
}

extension Bitmap {
    /// Pixels as the panel would show them (RGB565).
    var rgb565: [UInt16] { Pixels.rgb565(self) }
}

#if os(Windows)
/// Changes an access list the way a person would, with icacls.
func icacls(_ path: String, _ arguments: String...) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: (ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows") + "\\System32\\icacls.exe")
    process.arguments = [path] + arguments
    process.standardOutput = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0, "icacls \(arguments)")
}
#endif
