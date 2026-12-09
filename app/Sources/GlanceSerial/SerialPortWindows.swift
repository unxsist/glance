#if os(Windows)
import Foundation
import GlanceCore
import WinSDK

/// A USB serial port to a board on Windows, opened raw 8N1 without flow
/// control: the same type and behaviour as the POSIX `SerialPort`.
///
/// All I/O happens on one background thread with overlapped `ReadFile` and
/// `WriteFile`: `write` only queues bytes and never blocks, received bytes
/// and the close notice are delivered in order on `callbackQueue`. Bytes that
/// arrive before `onReceive` is set are kept and handed over once it is.
///
/// `path` is the port's name (`COM3`); it is opened as `\\.\COM3`, which
/// every port number needs from COM10 on. Windows opens a COM port for one
/// program at a time, so `exclusive` is always the case here.
public final class SerialPort: ByteTransport, ESPLink {
    /// How to open a port.
    public struct Options: Sendable {
        /// Line speed. Any rate the driver accepts, e.g. 115200, 921600, 2000000.
        public var baudRate: Int
        /// Refuse a second open of the same device. Windows always does.
        public var exclusive: Bool
        /// DTR/RTS to set right after opening. `nil` leaves the lines as the
        /// driver set them on open. Use `ModemLines.idle` (both released) for
        /// boards with the ESP32 auto-reset circuit; see `docs/serial.md`.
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
    /// Serialises the calls that change the line: speed and modem lines.
    private let lineLock = NSLock()
    private let handle: HANDLE
    /// Auto-reset event that wakes the I/O thread (new output, close).
    private let wakeEvent: HANDLE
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
    /// What DTR and RTS were last set to. Windows cannot read output lines
    /// back, and every `SetCommState` must carry them or it changes them.
    private var lines: ModemLines

    /// Opens and configures `path`. Throws `SerialPortError`.
    public init(path: String, options: Options = Options(), callbackQueue: DispatchQueue? = nil) throws {
        self.path = path
        self.callbackQueue = callbackQueue ?? DispatchQueue(label: "glance.serial.\(HostPaths.lastComponent(path))")
        self.currentBaud = options.baudRate
        guard options.baudRate > 0, options.baudRate <= 12_000_000 else { throw SerialPortError.unsupportedBaudRate(options.baudRate) }

        let device = SerialPort.devicePath(path)
        let opened = Win32.withWide(device) {
            CreateFileW($0, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_EXISTING),
                        DWORD(FILE_FLAG_OVERLAPPED), nil)
        }
        guard let opened, opened != Win32.invalidHandle else {
            let e = GetLastError()
            if e == DWORD(ERROR_ACCESS_DENIED) || e == DWORD(ERROR_SHARING_VIOLATION) { throw SerialPortError.busy(path: path) }
            throw SerialPortError.open(path: path, errno: Int32(bitPattern: e))
        }
        func fail(_ error: Error) -> Error { CloseHandle(opened); return error }

        // Lines as the driver left them; the DCB read below says which.
        var dcb = DCB()
        dcb.DCBlength = DWORD(MemoryLayout<DCB>.size)
        guard GetCommState(opened, &dcb) else {
            throw fail(SerialPortError.configure(errno: SerialPort.lastError, what: "GetCommState"))
        }
        let driverLines = ModemLines(dtr: dcb.fDtrControl == DWORD(DTR_CONTROL_ENABLE), rts: dcb.fRtsControl == DWORD(RTS_CONTROL_ENABLE))
        lines = options.modemLinesAfterOpen ?? driverLines

        // Big driver queues: a frame can be ~150 KB, the flasher sends 16 KB packets.
        _ = SetupComm(opened, 64 * 1024, 64 * 1024)
        SerialPort.configureRaw(&dcb, baudRate: options.baudRate, lines: lines)
        guard SetCommState(opened, &dcb) else {
            let e = SerialPort.lastError
            if e == Int32(ERROR_INVALID_PARAMETER) { throw fail(SerialPortError.unsupportedBaudRate(options.baudRate)) }
            throw fail(SerialPortError.configure(errno: e, what: "SetCommState \(options.baudRate)"))
        }
        // A read returns as soon as at least one byte is there, or after
        // 200 ms with none (so the I/O thread looks at its state now and
        // then even on a silent line). Writes have no timeout.
        var timeouts = COMMTIMEOUTS(ReadIntervalTimeout: DWORD.max, ReadTotalTimeoutMultiplier: DWORD.max,
                                    ReadTotalTimeoutConstant: 200, WriteTotalTimeoutMultiplier: 0, WriteTotalTimeoutConstant: 0)
        guard SetCommTimeouts(opened, &timeouts) else {
            throw fail(SerialPortError.configure(errno: SerialPort.lastError, what: "SetCommTimeouts"))
        }
        _ = PurgeComm(opened, DWORD(PURGE_RXCLEAR | PURGE_TXCLEAR))

        guard let event = CreateEventW(nil, false, false, nil) else {
            throw fail(SerialPortError.configure(errno: SerialPort.lastError, what: "CreateEvent"))
        }
        handle = opened
        wakeEvent = event

        let thread = Thread { [self] in self.ioLoop() }
        thread.name = "glance.serial.io"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    deinit {
        close()
        CloseHandle(wakeEvent)
    }

    /// `\\.\COM3` for `COM3`; a path that already names a device is kept.
    static func devicePath(_ path: String) -> String {
        path.hasPrefix("\\\\.\\") || path.hasPrefix("//./") ? path : "\\\\.\\" + path
    }

    static var lastError: Int32 { Int32(bitPattern: GetLastError()) }

    /// Raw 8N1: binary, no parity, no flow control of any kind, no error
    /// characters, and DTR/RTS held where `lines` says.
    static func configureRaw(_ dcb: inout DCB, baudRate: Int, lines: ModemLines) {
        dcb.BaudRate = DWORD(baudRate)
        dcb.ByteSize = 8
        dcb.Parity = BYTE(NOPARITY)
        dcb.StopBits = BYTE(ONESTOPBIT)
        dcb.fBinary = 1
        dcb.fParity = 0
        dcb.fOutxCtsFlow = 0
        dcb.fOutxDsrFlow = 0
        dcb.fDsrSensitivity = 0
        dcb.fTXContinueOnXoff = 1
        dcb.fOutX = 0
        dcb.fInX = 0
        dcb.fErrorChar = 0
        dcb.fNull = 0
        dcb.fAbortOnError = 0
        dcb.fDtrControl = DWORD(lines.dtr ? DTR_CONTROL_ENABLE : DTR_CONTROL_DISABLE)
        dcb.fRtsControl = DWORD(lines.rts ? RTS_CONTROL_ENABLE : RTS_CONTROL_DISABLE)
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
        if accepted { SetEvent(wakeEvent) }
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
        SetEvent(wakeEvent)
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
        guard (try? checkOpen()) != nil else { return nil }
        var dcb = DCB()
        dcb.DCBlength = DWORD(MemoryLayout<DCB>.size)
        return GetCommState(handle, &dcb) ? Int(dcb.BaudRate) : nil
    }

    /// Changes the line speed. Queued output is not waited for; call this when
    /// the link is idle.
    public func setBaudRate(_ rate: Int) throws {
        guard rate > 0, rate <= 12_000_000 else { throw SerialPortError.unsupportedBaudRate(rate) }
        try checkOpen()
        try lineLock.withLock {
            var dcb = DCB()
            dcb.DCBlength = DWORD(MemoryLayout<DCB>.size)
            guard GetCommState(handle, &dcb) else { throw SerialPortError.configure(errno: SerialPort.lastError, what: "GetCommState") }
            SerialPort.configureRaw(&dcb, baudRate: rate, lines: lock.withLock { lines })
            guard SetCommState(handle, &dcb) else {
                let e = SerialPort.lastError
                if e == Int32(ERROR_INVALID_PARAMETER) { throw SerialPortError.unsupportedBaudRate(rate) }
                throw SerialPortError.configure(errno: e, what: "SetCommState \(rate)")
            }
        }
        lock.withLock { currentBaud = rate }
    }

    /// Sets DTR and RTS (true = asserted, which pulls the line low on the USB
    /// bridge's pin).
    ///
    /// Windows changes one line per call (`EscapeCommFunction`), so the
    /// order matters for the ESP32 auto-reset circuit: DTR goes first, as
    /// esptool's Windows reset does, unless that would pass through "RTS
    /// alone asserted", which holds the chip in reset; then RTS goes first.
    public func setModemLines(dtr: Bool, rts: Bool) throws {
        try checkOpen()
        try lineLock.withLock {
            let old = lock.withLock { lines }
            let target = ModemLines(dtr: dtr, rts: rts)
            for step in SerialPort.lineOrder(from: old, to: target) {
                let function: Int32
                switch step {
                case .dtr(let on): function = on ? SETDTR : CLRDTR
                case .rts(let on): function = on ? SETRTS : CLRRTS
                }
                guard EscapeCommFunction(handle, DWORD(function)) else {
                    throw SerialPortError.modemControl(errno: SerialPort.lastError)
                }
                lock.withLock {
                    switch step {
                    case .dtr(let on): lines.dtr = on
                    case .rts(let on): lines.rts = on
                    }
                }
            }
        }
    }

    /// One line change of a `setModemLines` call.
    enum LineStep: Equatable {
        case dtr(Bool)
        case rts(Bool)
    }

    /// The line changes that take `old` to `new`, in a safe order (see
    /// `setModemLines`).
    static func lineOrder(from old: ModemLines, to new: ModemLines) -> [LineStep] {
        var steps: [LineStep] = []
        let dtrFirstPassesReset = !new.dtr && old.rts && !(new == ModemLines(dtr: false, rts: true))
        if dtrFirstPassesReset {
            if old.rts != new.rts { steps.append(.rts(new.rts)) }
            if old.dtr != new.dtr { steps.append(.dtr(new.dtr)) }
        } else {
            if old.dtr != new.dtr { steps.append(.dtr(new.dtr)) }
            if old.rts != new.rts { steps.append(.rts(new.rts)) }
        }
        return steps
    }

    /// The current DTR/RTS state, as last set (Windows cannot read output
    /// lines back from the driver).
    public func modemLines() throws -> ModemLines {
        try checkOpen()
        return lock.withLock { lines }
    }

    /// Drops bytes the driver has received but this port has not yet read.
    /// Bytes already read are still delivered to `onReceive`.
    public func discardInput() {
        guard (try? checkOpen()) != nil else { return }
        _ = PurgeComm(handle, DWORD(PURGE_RXCLEAR))
    }

    private func checkOpen() throws {
        try lock.withLock {
            guard !finished && !closing else { throw SerialPortError.closed }
        }
    }

    /// Bytes the driver still holds for sending, or nil if it cannot say.
    private func outputQueued() -> Int? {
        var errors: DWORD = 0
        var status = COMSTAT()
        return ClearCommError(handle, &errors, &status) ? Int(status.cbOutQue) : nil
    }

    // MARK: I/O thread

    private func ioLoop() {
        let readSize = 16 * 1024, writeSize = 64 * 1024
        // Overlapped operations write into these after the call returns, so
        // they live outside Swift arrays, at fixed addresses.
        let readBuffer = UnsafeMutableRawPointer.allocate(byteCount: readSize, alignment: 16)
        let writeBuffer = UnsafeMutableRawPointer.allocate(byteCount: writeSize, alignment: 16)
        let readOverlapped = UnsafeMutablePointer<OVERLAPPED>.allocate(capacity: 1)
        let writeOverlapped = UnsafeMutablePointer<OVERLAPPED>.allocate(capacity: 1)
        readOverlapped.initialize(to: OVERLAPPED())
        writeOverlapped.initialize(to: OVERLAPPED())
        let readEvent = CreateEventW(nil, true, false, nil)
        let writeEvent = CreateEventW(nil, true, false, nil)
        readOverlapped.pointee.hEvent = readEvent
        writeOverlapped.pointee.hEvent = writeEvent

        var readPending = false
        var writePending = false
        var drainDeadline: Date?
        var exitError: Error?

        func deliver(_ count: DWORD) {
            guard count > 0 else { return }
            let chunk = Data(bytes: readBuffer, count: Int(count))
            callbackQueue.async { [weak self] in self?.deliver(chunk) }
        }

        /// Moves what a finished write took off the front of the outbox.
        func wrote(_ count: DWORD) {
            lock.withLock {
                outboxOffset = min(outbox.count, outboxOffset + Int(count))
                if outboxOffset == outbox.count {
                    outbox.removeAll(keepingCapacity: outbox.capacity <= 1 << 20)
                    outboxOffset = 0
                } else if outboxOffset > 1 << 20 {
                    outbox.removeFirst(outboxOffset)
                    outboxOffset = 0
                }
            }
        }

        loop: while true {
            let (isClosing, hasOutput) = lock.withLock { (closing, outbox.count > outboxOffset) }
            if isClosing {
                // Also wait for the driver's own queue: closing the handle
                // discards what is still queued there.
                if !hasOutput && !writePending && (outputQueued() ?? 0) == 0 { break }
                if drainDeadline == nil { drainDeadline = Date().addingTimeInterval(0.5) }
                if Date() > drainDeadline! { break }
            }

            if !readPending {
                ResetEvent(readEvent)
                var got: DWORD = 0
                if ReadFile(handle, readBuffer, DWORD(readSize), &got, readOverlapped) {
                    deliver(got)
                    if got > 0 { continue }
                } else {
                    let e = GetLastError()
                    guard e == DWORD(ERROR_IO_PENDING) else {
                        // An unplugged USB bridge fails every call from here on
                        // (ERROR_ACCESS_DENIED, ERROR_GEN_FAILURE,
                        // ERROR_DEVICE_NOT_CONNECTED, depending on the driver).
                        exitError = SerialPortError.disconnected(errno: Int32(bitPattern: e))
                        break loop
                    }
                    readPending = true
                }
            }

            if hasOutput && !writePending {
                let count: Int = lock.withLock {
                    let n = min(outbox.count - outboxOffset, writeSize)
                    outbox.withUnsafeBytes { writeBuffer.copyMemory(from: $0.baseAddress! + outboxOffset, byteCount: n) }
                    return n
                }
                ResetEvent(writeEvent)
                var sent: DWORD = 0
                if WriteFile(handle, writeBuffer, DWORD(count), &sent, writeOverlapped) {
                    wrote(sent)
                    continue
                }
                let e = GetLastError()
                guard e == DWORD(ERROR_IO_PENDING) else {
                    exitError = SerialPortError.disconnected(errno: Int32(bitPattern: e))
                    break loop
                }
                writePending = true
            }

            var handles: [HANDLE?] = [wakeEvent, readEvent]
            if writePending { handles.append(writeEvent) }
            _ = handles.withUnsafeBufferPointer {
                WaitForMultipleObjects(DWORD($0.count), $0.baseAddress, false, isClosing ? 50 : INFINITE)
            }

            if readPending, WaitForSingleObject(readEvent, 0) == WAIT_OBJECT_0 {
                readPending = false
                var got: DWORD = 0
                if GetOverlappedResult(handle, readOverlapped, &got, false) {
                    deliver(got)
                } else {
                    let e = GetLastError()
                    if e != DWORD(ERROR_OPERATION_ABORTED) || !isClosing {
                        exitError = SerialPortError.disconnected(errno: Int32(bitPattern: e))
                        break loop
                    }
                }
            }
            if writePending, WaitForSingleObject(writeEvent, 0) == WAIT_OBJECT_0 {
                writePending = false
                var sent: DWORD = 0
                if GetOverlappedResult(handle, writeOverlapped, &sent, false) {
                    wrote(sent)
                } else {
                    exitError = SerialPortError.disconnected(errno: SerialPort.lastError)
                    break loop
                }
            }
        }

        // Pending operations must end before their buffers go.
        if readPending || writePending {
            _ = CancelIoEx(handle, nil)
            var n: DWORD = 0
            if readPending { _ = GetOverlappedResult(handle, readOverlapped, &n, true) }
            if writePending { _ = GetOverlappedResult(handle, writeOverlapped, &n, true) }
        }
        lock.withLock {
            finished = true
            outbox.removeAll()
            outboxOffset = 0
        }
        CloseHandle(handle)
        CloseHandle(readEvent)
        CloseHandle(writeEvent)
        readOverlapped.deallocate()
        writeOverlapped.deallocate()
        readBuffer.deallocate()
        writeBuffer.deallocate()
        let finalError = exitError
        callbackQueue.async { [weak self] in self?.finish(finalError) }
        ioDone.signal()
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
