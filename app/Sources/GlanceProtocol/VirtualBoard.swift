import Foundation
import GlanceCore

/// A software model of a Glance board: it consumes the host's byte stream,
/// keeps a 320x240 RGB565 framebuffer, answers HELLO and FRAME_END, goes idle
/// like the firmware and can inject touches and button presses. Use it for
/// hardware-free "virtual boards" and in tests; `makeTransport` gives the
/// host end of a link to it.
///
/// Thread-safe: state is behind a lock, so a UI can read `snapshot()` while
/// the link feeds bytes on another queue.
public final class VirtualBoard: @unchecked Sendable {
    /// Counters, comparable with the firmware decoder's (`firmware/host/replay`).
    public struct Stats: Equatable, Sendable {
        public var packets = 0
        public var errors = 0
        public var draws = 0
        public var badDraws = 0
        public var frames = 0
        public var hellos = 0
        public var other = 0

        /// The line `replay` prints, so scripts can compare them.
        public var line: String {
            "packets=\(packets) errors=\(errors) draws=\(draws) bad_draws=\(badDraws) frames=\(frames) hellos=\(hellos) other=\(other)"
        }
    }

    public static let firmwareVersion: (UInt8, UInt8, UInt8) = (0, 2, 0)

    public let width = Wire.width
    public let height = Wire.height
    public let uid: [UInt8]
    public let touchKind: TouchKind
    /// Seconds without a valid packet before the idle screen. Firmware: 5.
    public var idleTimeout: Double
    /// Advertise and decode the JPEG encoding (firmware 0.2.0 and later).
    public var supportsJPEG = true

    /// Bytes the board sends to the host. Called outside the lock.
    public var onSend: ((Data) -> Void)?
    /// Called after the framebuffer or visible state changed.
    public var onChange: (() -> Void)?

    private let lock = NSLock()
    private let clock: () -> Double
    private var framer = PacketFramer()
    private var fb: [UInt16]
    private var _stats = Stats()
    private var errorsSinceAck = 0
    private var _isIdle = true
    private var bootFlagPending = true
    private var incompatibleHost = false
    private var lastValid: Double
    private var lastLight: Double
    private var _backlight: UInt8 = 255
    private var _led: (UInt8, UInt8, UInt8) = (0, 0, 0)
    private var _flipped = false
    private var _calibration: TouchCalibration?
    private var timeSync: (unix: UInt32, tz: Int16, at: Double)?
    private var idleMinute = -1
    private var outbox: [UInt8] = []

    /// - Parameters:
    ///   - uid: six bytes like an ESP32 MAC; random if nil.
    ///   - clock: seconds, monotonic. Drives the idle timeout.
    public init(uid: [UInt8]? = nil, touch: TouchKind = .virtual, idleTimeout: Double = 5,
                clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.uid = uid ?? [0x02] + (0..<5).map { _ in UInt8.random(in: 0...255) }
        self.touchKind = touch
        self.idleTimeout = idleTimeout
        self.clock = clock
        fb = [UInt16](repeating: 0, count: Wire.width * Wire.height)
        lastValid = clock()
        lastLight = lastValid
    }

    // MARK: - State

    public var framebuffer: [UInt16] { locked { fb } }
    /// The framebuffer as the panel receives it: RGB565, high byte first.
    public var framebufferBytes: [UInt8] { Pixels.bigEndianBytes(framebuffer) }
    /// The screen as a bitmap, for showing the virtual board.
    public func snapshot() -> Bitmap { Pixels.bitmap(framebuffer, width: width, height: height) }
    public var stats: Stats { locked { _stats } }
    public var isIdle: Bool { locked { _isIdle } }
    public var backlight: UInt8 { locked { _backlight } }
    public var led: (r: UInt8, g: UInt8, b: UInt8) { locked { _led } }
    public var flipped: Bool { locked { _flipped } }
    public var calibration: TouchCalibration? { locked { _calibration } }
    /// Backlight as the viewer would see it: dimmed to a quarter when idle.
    public var effectiveBacklight: UInt8 { locked { _isIdle ? _backlight / 4 : _backlight } }

    // MARK: - Input from the host

    /// Feeds bytes from the host.
    public func receive<S: Sequence>(_ bytes: S) where S.Element == UInt8 {
        var changed = false
        locked {
            for event in framer.push(bytes) {
                switch event {
                case .packet(let packet):
                    changed = handle(packet) || changed
                case .error(.malformed(let type)):
                    // Passed the CRC but too short for its type. Counted the
                    // way firmware/host/replay.c counts it.
                    lastValid = clock()
                    errorsSinceAck += 1
                    if type == MessageType.draw { _stats.badDraws += 1 }
                    else if type != MessageType.frameEnd && type != MessageType.hello { _stats.other += 1 }
                case .error:
                    break // counted below from the framer
                case .text:
                    break
                }
            }
            let framingErrors = framer.errors
            if framingErrors > framerErrorsSeen {
                errorsSinceAck += framingErrors - framerErrorsSeen
                _stats.errors += framingErrors - framerErrorsSeen
                framerErrorsSeen = framingErrors
            }
            _stats.packets = framer.packets
        }
        flush()
        if changed { onChange?() }
    }

    private var framerErrorsSeen = 0

    /// Runs under the lock. Returns true if the screen changed.
    private func handle(_ packet: Packet) -> Bool {
        lastValid = clock()
        switch packet {
        case .hello(let version):
            _stats.hellos += 1
            incompatibleHost = version != Wire.protocolVersion
            errorsSinceAck = 0
            sendInfo()
        case .draw(let d):
            // Decoded in full before anything is drawn, as the firmware does.
            guard !incompatibleHost, supportsJPEG || d.encoding != .jpeg,
                  let px = Pixels.decode(d, width: width, height: height) else {
                _stats.badDraws += 1
                errorsSinceAck += 1
                return false
            }
            if _isIdle {
                _isIdle = false
                for i in fb.indices { fb[i] = 0 }
                sendInfo(extra: .idle)
            }
            Pixels.paste(px, into: &fb, at: d.rect, width: width)
            _stats.draws += 1
            return true
        case .frameEnd(let seq):
            _stats.frames += 1
            send(.ack(seq: seq, errors: UInt16(clamping: errorsSinceAck)))
            errorsSinceAck = 0
        case .backlight(let level):
            _stats.other += 1
            _backlight = level
            return true
        case .led(let r, let g, let b):
            _stats.other += 1
            _led = (r, g, b)
            return true
        case .time(let unix, let tz):
            _stats.other += 1
            timeSync = (unix, tz, clock())
        case .rotate(let flipped):
            _stats.other += 1
            return setFlippedLocked(flipped)
        case .touchCalibration(let c):
            _stats.other += 1
            _calibration = c == .reset ? nil : c
        case .config(let key, let value):
            _stats.other += 1
            if key == ConfigKey.idleTimeout.rawValue, value >= 2, value <= 600 { idleTimeout = Double(value) }
            send(.log(level: 0, text: "config \(key)=\(value) saved"))
        case .reboot:
            _stats.other += 1
            rebootLocked()
            return true
        case .bye:
            _stats.other += 1
            enterIdle()
            return true
        default:
            _stats.other += 1
        }
        return false
    }

    // MARK: - Device behaviour

    /// Starts like a freshly reset board: boot log text, then INFO with the
    /// boot and idle flags, then the idle screen.
    public func boot() {
        locked { rebootLocked() }
        flush()
        onChange?()
    }

    private func rebootLocked() {
        framer = PacketFramer()
        framerErrorsSeen = 0
        errorsSinceAck = 0
        bootFlagPending = true
        incompatibleHost = false
        timeSync = nil
        lastValid = clock()
        let log = "glance: virtual board \(uidString)\r\nglance: link starting\r\n"
        outbox += Array(log.utf8) + [0]
        enterIdle()
        sendInfo()
    }

    /// Call regularly (the transport does, every 100 ms): drives the idle
    /// timeout, the idle clock and the LIGHT heartbeat.
    public func tick() {
        var changed = false
        locked {
            let now = clock()
            if !_isIdle, now - lastValid >= idleTimeout {
                enterIdle()
                changed = true
            } else if _isIdle, currentMinute() != idleMinute {
                drawIdleScreen()
                changed = true
            }
            if now - lastLight >= 2 {
                lastLight = now
                send(.light(2048))
            }
        }
        flush()
        if changed { onChange?() }
    }

    /// Injects a touch at a logical point, as the firmware reports it.
    public func touch(_ phase: TouchEvent.Phase, at point: Point) {
        let x = max(0, min(width - 1, point.x)), y = max(0, min(height - 1, point.y))
        locked { send(.touch(phase: phase, x: x, y: y, rawX: x, rawY: y)) }
        flush()
    }

    /// Presses the BOOT button. A long press flips the screen, as on the board.
    public func pressBoot(long: Bool = false) {
        locked {
            send(.button(id: 0, event: .down))
            send(.button(id: 0, event: .up))
            send(.button(id: 0, event: long ? .longPress : .shortPress))
            if long { _ = setFlippedLocked(!_flipped) }
        }
        flush()
        onChange?()
    }

    /// Like the firmware: the panel's memory is now addressed the other way
    /// round, so host content is gone; ask for a full frame.
    private func setFlippedLocked(_ flipped: Bool) -> Bool {
        guard flipped != _flipped else { return false }
        _flipped = flipped
        if _isIdle {
            drawIdleScreen()
        } else {
            for i in fb.indices { fb[i] = 0 }
            sendInfo(extra: .idle)
        }
        return true
    }

    private func enterIdle() {
        _isIdle = true
        drawIdleScreen()
    }

    private func currentMinute() -> Int {
        guard let t = timeSync else { return -2 }
        return Int((Double(t.unix) + clock() - t.at) / 60)
    }

    /// A simple stand-in for the firmware's clock face.
    private func drawIdleScreen() {
        idleMinute = currentMinute()
        let context = RenderContext()
        let canvas = Canvas(width: width, height: height, fill: context.theme.background)
        let fonts = context.fonts
        if let t = timeSync {
            let local = Int(t.unix) + Int(t.tz) * 60 + Int(clock() - t.at)
            let minutes = ((local / 60) % 1440 + 1440) % 1440
            let text = String(format: "%02d:%02d", minutes / 60, minutes % 60)
            _ = canvas.text(text, at: Point(width / 2, 80), font: fonts.numeral, context.theme.accent, align: .center)
            _ = canvas.text("VIRTUAL BOARD", at: Point(width / 2, 170), font: fonts.labelSmall, context.theme.textDim, align: .center)
        } else {
            _ = canvas.text("WAITING FOR GLANCE", at: Point(width / 2, 96), font: fonts.label, context.theme.accent, align: .center)
            _ = canvas.text(uidString, at: Point(width / 2, 124), font: fonts.small, context.theme.textDim, align: .center)
        }
        fb = Pixels.rgb565(canvas.bitmap)
    }

    private var uidString: String { uid.map { String(format: "%02x", $0) }.joined(separator: ":") }

    private func sendInfo(extra: BoardInfo.Flags = []) {
        var info = BoardInfo()
        info.firmwareVersion = VirtualBoard.firmwareVersion
        info.panel = PanelKind.virtual.rawValue
        info.touch = touchKind.rawValue
        info.uid = uid
        info.encodings = supportsJPEG ? 0b111 : 0b011
        var flags = extra
        if _isIdle { flags.insert(.idle) }
        if bootFlagPending { flags.insert(.boot) }
        if timeSync != nil { flags.insert(.timeSynced) }
        if _calibration != nil { flags.insert(.touchCalibrated) }
        if _flipped { flags.insert(.flipped) }
        info.flags = flags
        info.uptimeMs = UInt32(clamping: Int(clock() * 1000))
        bootFlagPending = false
        send(.info(info))
    }

    private func send(_ packet: Packet) {
        packet.encode(into: &outbox)
    }

    private func flush() {
        let data: [UInt8] = locked {
            defer { outbox.removeAll(keepingCapacity: true) }
            return outbox
        }
        if !data.isEmpty { onSend?(Data(data)) }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    // MARK: - Transport

    /// The host end of a link to this board. With a queue, bytes cross the
    /// link asynchronously on it and the board ticks every 100 ms; without,
    /// nothing moves until `pump()` (deterministic, for tests).
    public func makeTransport(queue: DispatchQueue? = nil) -> VirtualBoardTransport {
        VirtualBoardTransport(board: self, queue: queue)
    }
}

/// A `ByteTransport` whose far end is a `VirtualBoard`.
public final class VirtualBoardTransport: ByteTransport, @unchecked Sendable {
    public var onReceive: ((Data) -> Void)?
    public var onClose: ((Error?) -> Void)?
    public let board: VirtualBoard
    private let queue: DispatchQueue?
    private var timer: DispatchSourceTimer?
    private var toBoard: [Data] = []
    private var toHost: [Data] = []
    private var closed = false
    private let lock = NSLock()

    init(board: VirtualBoard, queue: DispatchQueue?) {
        self.board = board
        self.queue = queue
        board.onSend = { [weak self] data in
            guard let self else { return }
            if let queue = self.queue {
                queue.async { if !self.isClosed { self.onReceive?(data) } }
            } else {
                self.lock.lock(); self.toHost.append(data); self.lock.unlock()
            }
        }
        if let queue {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
            timer.setEventHandler { [weak board] in board?.tick() }
            timer.resume()
            self.timer = timer
        }
    }

    private var isClosed: Bool {
        lock.lock(); defer { lock.unlock() }
        return closed
    }

    public func write(_ data: Data) {
        guard !isClosed else { return }
        if let queue {
            queue.async { [board] in board.receive(data) }
        } else {
            lock.lock(); toBoard.append(data); lock.unlock()
        }
    }

    /// Delivers queued bytes both ways until nothing is left (queue-less
    /// mode only). Returns the number of chunks delivered.
    @discardableResult
    public func pump(maxRounds: Int = 1000) -> Int {
        var delivered = 0
        for _ in 0..<maxRounds {
            lock.lock()
            let down = toBoard, up = toHost
            toBoard.removeAll(); toHost.removeAll()
            lock.unlock()
            if down.isEmpty && up.isEmpty { break }
            for d in down { board.receive(d) }
            for d in up where !isClosed { onReceive?(d) }
            delivered += down.count + up.count
        }
        return delivered
    }

    public func close() {
        lock.lock()
        let wasClosed = closed
        closed = true
        lock.unlock()
        guard !wasClosed else { return }
        timer?.cancel()
        timer = nil
        board.onSend = nil
        onClose?(nil)
    }
}
