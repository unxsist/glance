import Foundation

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
        guard fd >= 0, grantpt(fd) == 0, unlockpt(fd) == 0, let name = ptsname(fd) else {
            throw POSIXError(.ENODEV)
        }
        slavePath = String(cString: name)
        #else
        // Glibc's Swift module hides posix_openpt and friends (they need
        // _XOPEN_SOURCE), so do what they do: open ptmx, unlock, ask the number.
        let fd = open("/dev/ptmx", O_RDWR | O_NOCTTY)
        var unlock: Int32 = 0
        var number: UInt32 = 0
        guard fd >= 0, ioctl(fd, 0x4004_5431 /* TIOCSPTLCK */, &unlock) == 0,
              ioctl(fd, 0x8004_5430 /* TIOCGPTN */, &number) == 0 else {
            throw POSIXError(.ENODEV)
        }
        slavePath = "/dev/pts/\(number)"
        #endif
        master = fd
        // Raw mode on the master applies to the slave's line discipline too,
        // so nothing is echoed or translated before SerialPort configures it.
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

    /// Writes everything, waiting while the pty buffer is full.
    func write(_ data: Data) {
        let bytes = [UInt8](data)
        var offset = 0
        while offset < bytes.count {
            let n = bytes[offset...].withUnsafeBufferPointer { Glibc_write(master, $0.baseAddress!, $0.count) }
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

    /// Reads whatever arrives within `timeout`. Nil when the slave side has
    /// closed (EIO on Linux) and nothing is left.
    func read(timeout: TimeInterval) -> Data? {
        var p = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
        let ready = poll(&p, 1, Int32(timeout * 1000))
        if ready <= 0 { return Data() }
        var buffer = [UInt8](repeating: 0, count: 65536)
        let n = Glibc_read(master, &buffer, buffer.count)
        if n > 0 { return Data(buffer[0..<n]) }
        if n < 0 && (errno == EAGAIN || errno == EINTR) { return Data() }
        return nil
    }

    /// Reads until `count` bytes have arrived or `timeout` passes.
    func read(count: Int, timeout: TimeInterval) -> Data {
        var out = Data()
        let deadline = Date().addingTimeInterval(timeout)
        while out.count < count, Date() < deadline {
            guard let chunk = read(timeout: min(0.1, max(0.001, deadline.timeIntervalSinceNow))) else { break }
            out.append(chunk)
        }
        return out
    }
}

@inline(__always) func Glibc_write(_ fd: Int32, _ p: UnsafeRawPointer, _ n: Int) -> Int { write(fd, p, n) }
@inline(__always) func Glibc_read(_ fd: Int32, _ p: UnsafeMutableRawPointer, _ n: Int) -> Int { read(fd, p, n) }
#endif

/// Waits for a condition with a timeout, polling. For test assertions.
func eventually(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        Thread.sleep(forTimeInterval: 0.01)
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
