import Foundation
import GlanceCore

#if os(Windows)
import WinSDK
#elseif canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Everything that can go wrong with a serial port.
public enum SerialPortError: Error, Equatable, CustomStringConvertible {
    case open(path: String, errno: Int32)
    case busy(path: String)
    case configure(errno: Int32, what: String)
    case unsupportedBaudRate(Int)
    case modemControl(errno: Int32)
    /// The device went away (unplugged) or the far end hung up.
    case disconnected(errno: Int32)
    case closed

    public var description: String {
        switch self {
        case let .open(path, e): return "Cannot open \(path): \(SerialPortError.text(e))"
        case let .busy(path): return "\(path) is in use by another program"
        case let .configure(e, what): return "Cannot configure the port (\(what)): \(SerialPortError.text(e))"
        case let .unsupportedBaudRate(rate): return "Baud rate \(rate) is not supported"
        case let .modemControl(e): return "Cannot set DTR/RTS: \(SerialPortError.text(e))"
        case let .disconnected(e): return e == 0 ? "The device was disconnected" : "The device was disconnected (\(SerialPortError.text(e)))"
        case .closed: return "The port is closed"
        }
    }

    /// The system's words for an error code: `errno` on POSIX, a Win32
    /// error code on Windows.
    static func text(_ e: Int32) -> String {
        #if os(Windows)
        return Win32.errorText(DWORD(bitPattern: e))
        #else
        return String(cString: strerror(e))
        #endif
    }

    /// True when DTR/RTS cannot be driven at all on this kind of device
    /// (pseudo-terminals, some network serial bridges).
    public var isModemControlUnsupported: Bool {
        #if os(Windows)
        if case let .modemControl(e) = self {
            return e == ERROR_INVALID_FUNCTION || e == ERROR_NOT_SUPPORTED || e == ERROR_INVALID_PARAMETER
        }
        #else
        if case let .modemControl(e) = self { return e == ENOTTY || e == EINVAL }
        #endif
        return false
    }
}

// Windows: SerialPortWindows.swift.
#if !os(Windows)
/// A USB serial port to a board, opened raw 8N1 without flow control.
///
/// All I/O happens on one background thread that polls the descriptor:
/// `write` only queues bytes and never blocks, received bytes and the close
/// notice are delivered in order on `callbackQueue`. Bytes that arrive before
/// `onReceive` is set are kept and handed over once it is.
///
/// Opening does not reset the board as far as the OS allows: see
/// `docs/serial.md` ("Auto-reset") and `ResetSequence` for the explicit
/// resets.
public final class SerialPort: ByteTransport, ESPLink {
    /// How to open a port.
    public struct Options: Sendable {
        /// Line speed. Any rate the driver accepts, e.g. 115200, 921600, 2000000.
        public var baudRate: Int
        /// Refuse a second open of the same device (TIOCEXCL).
        public var exclusive: Bool
        /// DTR/RTS to set right after opening, written together in one call.
        /// `nil` leaves whatever the driver set on open. Use
        /// `ModemLines.idle` (both released) for boards with the ESP32
        /// auto-reset circuit; see `docs/serial.md`.
        public var modemLinesAfterOpen: ModemLines?

        public init(baudRate: Int = 921_600, exclusive: Bool = true, modemLinesAfterOpen: ModemLines? = .idle) {
            self.baudRate = baudRate
            self.exclusive = exclusive
            self.modemLinesAfterOpen = modemLinesAfterOpen
        }
    }

    public let path: String
    /// Queue on which `onReceive` and `onClose` run.
    public let callbackQueue: DispatchQueue

    private let lock = NSLock()
    private var fd: Int32
    private var wakeRead: Int32
    private var wakeWrite: Int32
    private var outbox = [UInt8]()
    private var outboxOffset = 0
    private var closing = false
    private var finished = false
    private var receiveHandler: ((Data) -> Void)?
    private var closeHandler: ((Error?) -> Void)?
    private var backlog = [Data]()
    private var pendingClose: (error: Error?, set: Bool) = (nil, false)
    private var closeDelivered = false
    private let ioDone = DispatchSemaphore(value: 0)
    private var currentBaud: Int

    /// Opens and configures `path`. Throws `SerialPortError`.
    public init(path: String, options: Options = Options(), callbackQueue: DispatchQueue? = nil) throws {
        self.path = path
        self.callbackQueue = callbackQueue ?? DispatchQueue(label: "glance.serial.\((path as NSString).lastPathComponent)")
        self.currentBaud = options.baudRate

        // O_NONBLOCK also keeps open() from waiting for carrier on call-in
        // devices; O_NOCTTY keeps the port from becoming our controlling tty.
        let fd = Glance_open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else {
            let e = errno
            throw e == EBUSY ? SerialPortError.busy(path: path) : SerialPortError.open(path: path, errno: e)
        }
        func fail(_ error: Error) -> Error { _ = Glance_close(fd); return error }

        if options.exclusive, ioctl(fd, SerialPlatform.TIOCEXCL) != 0 {
            let e = errno
            // Pseudo-terminals on some systems refuse TIOCEXCL; that is not fatal.
            if e != ENOTTY && e != EINVAL { throw fail(SerialPortError.configure(errno: e, what: "TIOCEXCL")) }
        }
        do {
            try SerialPlatform.configureRaw(fd: fd, baudRate: options.baudRate)
            if let lines = options.modemLinesAfterOpen {
                do {
                    try SerialPlatform.setModemLines(fd: fd, dtr: lines.dtr, rts: lines.rts)
                } catch let error as SerialPortError where error.isModemControlUnsupported {
                    // A pty or a bridge without modem lines: nothing to protect.
                }
            }
        } catch {
            throw fail(error)
        }
        tcflush(fd, TCIOFLUSH)

        var pipeFDs: [Int32] = [0, 0]
        guard pipe(&pipeFDs) == 0 else { throw fail(SerialPortError.configure(errno: errno, what: "pipe")) }
        for p in pipeFDs { _ = fcntl(p, F_SETFL, fcntl(p, F_GETFL) | O_NONBLOCK) }
        self.fd = fd
        self.wakeRead = pipeFDs[0]
        self.wakeWrite = pipeFDs[1]

        let thread = Thread { [self] in self.ioLoop() }
        thread.name = "glance.serial.io"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    deinit {
        close()
    }

    // MARK: ByteTransport

    public var onReceive: ((Data) -> Void)? {
        get { lock.withLock { receiveHandler } }
        set {
            lock.withLock { receiveHandler = newValue }
            if newValue != nil { callbackQueue.async { [weak self] in self?.flushBacklog() } }
        }
    }

    public var onClose: ((Error?) -> Void)? {
        get { lock.withLock { closeHandler } }
        set {
            lock.withLock { closeHandler = newValue }
            if newValue != nil { callbackQueue.async { [weak self] in self?.deliverCloseIfPending() } }
        }
    }

    /// Queues bytes for sending. Never blocks; bytes written after `close`
    /// are dropped.
    public func write(_ data: Data) {
        guard !data.isEmpty else { return }
        let accepted: Bool = lock.withLock {
            guard !closing && !finished else { return false }
            outbox.append(contentsOf: data)
            return true
        }
        if accepted { wake() }
    }

    /// Closes the port. Bytes already queued get up to half a second to drain.
    /// Blocks until the I/O thread has finished; `onClose(nil)` follows on
    /// `callbackQueue` (unless the port had already closed with an error).
    public func close() {
        let alreadyFinished: Bool = lock.withLock {
            if finished || closing { return true }
            closing = true
            return false
        }
        guard !alreadyFinished else { return }
        wake()
        ioDone.wait()
    }

    /// True until the port has closed for any reason.
    public var isOpen: Bool { lock.withLock { !finished && !closing } }

    /// Number of queued bytes not yet handed to the driver.
    public var pendingWriteCount: Int { lock.withLock { outbox.count - outboxOffset } }

    // MARK: Line control

    /// The current line speed.
    public var baudRate: Int { lock.withLock { currentBaud } }

    /// The rate the driver reports, read back from it; nil if it cannot say.
    public func driverBaudRate() -> Int? {
        guard let fd = try? openDescriptor() else { return nil }
        return SerialPlatform.baudRate(fd: fd)
    }

    /// Changes the line speed. Queued output is not waited for; call this when
    /// the link is idle.
    public func setBaudRate(_ rate: Int) throws {
        let fd = try openDescriptor()
        try SerialPlatform.setBaudRate(fd: fd, rate)
        lock.withLock { currentBaud = rate }
    }

    /// Sets DTR and RTS together (true = asserted, which pulls the line low on
    /// the USB bridge's pin). Throws `SerialPortError.modemControl` with
    /// ENOTTY on devices without modem lines, such as pseudo-terminals.
    public func setModemLines(dtr: Bool, rts: Bool) throws {
        try SerialPlatform.setModemLines(fd: try openDescriptor(), dtr: dtr, rts: rts)
    }

    /// The current DTR/RTS state.
    public func modemLines() throws -> ModemLines {
        let bits = try SerialPlatform.modemBits(fd: try openDescriptor())
        return ModemLines(dtr: bits & SerialPlatform.TIOCM_DTR != 0, rts: bits & SerialPlatform.TIOCM_RTS != 0)
    }

    /// Drops bytes the driver has received but this port has not yet read.
    /// Bytes already read are still delivered to `onReceive`.
    public func discardInput() {
        if let fd = try? openDescriptor() { tcflush(fd, TCIFLUSH) }
    }

    private func openDescriptor() throws -> Int32 {
        try lock.withLock {
            guard !finished && !closing else { throw SerialPortError.closed }
            return fd
        }
    }

    // MARK: I/O thread

    private func wake() {
        var byte: UInt8 = 1
        _ = Glance_write(wakeWrite, &byte, 1)
    }

    private func ioLoop() {
        var readBuffer = [UInt8](repeating: 0, count: 16 * 1024)
        var drainDeadline: Date?
        var exitError: Error?

        loop: while true {
            let (isClosing, hasOutput) = lock.withLock { (closing, outbox.count > outboxOffset) }
            if isClosing {
                // Also wait for the driver's own queue: macOS discards what
                // is still queued when the last descriptor closes.
                if !hasOutput && (SerialPlatform.outputQueued(fd: fd) ?? 0) == 0 { break }
                if drainDeadline == nil { drainDeadline = Date().addingTimeInterval(0.5) }
                if Date() > drainDeadline! { break }
            }

            var fds = [
                pollfd(fd: fd, events: Int16(POLLIN) | (hasOutput ? Int16(POLLOUT) : 0), revents: 0),
                pollfd(fd: wakeRead, events: Int16(POLLIN), revents: 0),
            ]
            let ready = poll(&fds, 2, isClosing ? 50 : -1)
            if ready < 0 {
                if errno == EINTR { continue }
                exitError = SerialPortError.disconnected(errno: errno)
                break
            }
            if fds[1].revents & Int16(POLLIN) != 0 {
                var sink = [UInt8](repeating: 0, count: 64)
                while Glance_read(wakeRead, &sink, sink.count) > 0 {}
            }

            let revents = fds[0].revents
            if revents & Int16(POLLNVAL) != 0 {
                exitError = SerialPortError.disconnected(errno: EBADF)
                break
            }
            // Read on POLLHUP/POLLERR too: the read is what tells a final burst
            // of data apart from the device going away.
            if revents & (Int16(POLLIN) | Int16(POLLHUP) | Int16(POLLERR)) != 0 {
                while true {
                    let n = Glance_read(fd, &readBuffer, readBuffer.count)
                    if n > 0 {
                        let chunk = Data(readBuffer[0..<n])
                        callbackQueue.async { [weak self] in self?.deliver(chunk) }
                        if n < readBuffer.count { break }
                        continue
                    }
                    if n == 0 {
                        // End of file: the far end hung up (pty) or the device vanished.
                        exitError = SerialPortError.disconnected(errno: 0)
                        break loop
                    }
                    let e = errno
                    if e == EAGAIN || e == EWOULDBLOCK || e == EINTR { break }
                    // ENXIO and EIO are what an unplugged USB serial device returns.
                    exitError = SerialPortError.disconnected(errno: e)
                    break loop
                }
                if revents & Int16(POLLIN) == 0 && revents & Int16(POLLHUP) != 0 {
                    // Hung up with nothing left to read, yet read() did not say so
                    // (some drivers keep returning EAGAIN). Treat as gone.
                    exitError = SerialPortError.disconnected(errno: 0)
                    break
                }
            }

            if revents & Int16(POLLOUT) != 0 {
                if let error = flushOutbox() {
                    exitError = error
                    break
                }
            }
        }

        let descriptor = fd
        lock.withLock {
            finished = true
            outbox.removeAll()
            outboxOffset = 0
        }
        // Exclusive access belongs to the terminal, not to this descriptor: if
        // another process keeps the device open (a serial-over-network bridge
        // holding its pseudo-terminal), the flag would outlive this port and
        // lock every later open out.
        _ = ioctl(descriptor, SerialPlatform.TIOCNXCL)
        _ = Glance_close(descriptor)
        _ = Glance_close(wakeRead)
        _ = Glance_close(wakeWrite)
        let finalError = exitError
        callbackQueue.async { [weak self] in self?.finish(finalError) }
        ioDone.signal()
    }

    /// Writes as much of the outbox as the driver takes. Returns an error only
    /// when the device is gone.
    private func flushOutbox() -> Error? {
        while true {
            let result: Int = lock.withLock {
                let remaining = outbox.count - outboxOffset
                guard remaining > 0 else { return 0 }
                let n = outbox.withUnsafeBufferPointer { buffer in
                    Glance_write(fd, buffer.baseAddress! + outboxOffset, min(remaining, 64 * 1024))
                }
                if n > 0 {
                    outboxOffset += n
                    if outboxOffset == outbox.count {
                        outbox.removeAll(keepingCapacity: outbox.capacity <= 1 << 20)
                        outboxOffset = 0
                    } else if outboxOffset > 1 << 20 {
                        outbox.removeFirst(outboxOffset)
                        outboxOffset = 0
                    }
                    return n
                }
                return n < 0 ? -Int(errno) : -Int(EAGAIN)
            }
            if result == 0 { return nil }
            if result > 0 { continue }
            let e = Int32(-result)
            if e == EAGAIN || e == EWOULDBLOCK || e == EINTR { return nil }
            return SerialPortError.disconnected(errno: e)
        }
    }

    // MARK: Callback queue

    private func deliver(_ chunk: Data) {
        if let handler = lock.withLock({ receiveHandler }) {
            handler(chunk)
        } else {
            lock.withLock { backlog.append(chunk) }
        }
    }

    private func flushBacklog() {
        while true {
            let next: (Data, (Data) -> Void)? = lock.withLock {
                guard let handler = receiveHandler, !backlog.isEmpty else { return nil }
                return (backlog.removeFirst(), handler)
            }
            guard let (chunk, handler) = next else { return }
            handler(chunk)
        }
    }

    private func finish(_ error: Error?) {
        lock.withLock { pendingClose = (error, true) }
        deliverCloseIfPending()
    }

    private func deliverCloseIfPending() {
        flushBacklog()
        let handler: ((Error?) -> Void)? = lock.withLock {
            guard pendingClose.set, !closeDelivered, let handler = closeHandler else { return nil }
            closeDelivered = true
            return handler
        }
        handler?(lock.withLock { pendingClose.error })
    }
}

#endif

/// The state of the two modem-control lines. `true` means asserted, which
/// drives the bridge's pin low.
public struct ModemLines: Equatable, Hashable, Sendable, CustomStringConvertible {
    public var dtr: Bool
    public var rts: Bool

    public init(dtr: Bool, rts: Bool) {
        self.dtr = dtr
        self.rts = rts
    }

    /// Both released. With the ESP32 auto-reset circuit: EN high, GPIO0 high,
    /// the chip runs normally.
    public static let idle = ModemLines(dtr: false, rts: false)

    public var description: String { "DTR=\(dtr ? 1 : 0) RTS=\(rts ? 1 : 0)" }
}

#if !os(Windows)
// Thin wrappers so the libc names do not clash with methods on this type.
@inline(__always) func Glance_open(_ path: String, _ flags: Int32) -> Int32 { open(path, flags) }
@inline(__always) func Glance_close(_ fd: Int32) -> Int32 { close(fd) }
@inline(__always) func Glance_read(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int) -> Int { read(fd, buffer, count) }
@inline(__always) func Glance_write(_ fd: Int32, _ buffer: UnsafeRawPointer, _ count: Int) -> Int { write(fd, buffer, count) }
#endif
