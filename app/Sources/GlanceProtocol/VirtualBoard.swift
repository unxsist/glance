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
        /// Not a counter: the scroll offset the panel is at (SCROLL).
        public var scroll = 0

        /// The line `replay` prints, so scripts can compare them.
        public var line: String {
            "packets=\(packets) errors=\(errors) draws=\(draws) bad_draws=\(badDraws) frames=\(frames) hellos=\(hellos) other=\(other) scroll=\(scroll)"
        }
    }

    public static let firmwareVersion: (UInt8, UInt8, UInt8) = (0, 5, 0)

    public let width = Wire.width
    public let height = Wire.height
    public let uid: [UInt8]
    public let touchKind: TouchKind
    /// Seconds without a valid packet before the idle screen. Firmware: 5.
    public var idleTimeout: Double
    /// Advertise and decode the JPEG encoding (firmware 0.2.0 and later).
    public var supportsJPEG = true
    /// Advertise and decode the DEFLATE565 encoding (firmware 0.4.0 and
    /// later). False behaves like older firmware: the bit is missing from
    /// INFO and a DEFLATE565 DRAW is a bad DRAW.
    public var supportsDeflate = true
    /// Advertise and obey SCROLL (firmware 0.5.0 and later). False behaves
    /// like older firmware: no feature bit in INFO, SCROLL ignored as an
    /// unknown packet.
    public var supportsScroll = true
    /// Fastest line rate offered to SPEED, as firmware 0.2 offers it; 0
    /// behaves like older firmware: no max_baud in INFO, SPEED ignored.
    public var maxBaud = 2_000_000

    /// Bytes the board sends to the host. Called outside the lock.
    public var onSend: ((Data) -> Void)?
    /// Like `onSend`, with the line rate the bytes went out at (the
    /// transport needs the rate to model a mismatch). Both are called.
    public var onSendAtBaud: ((Data, Int) -> Void)?
    /// Called after the framebuffer or visible state changed.
    public var onChange: (() -> Void)?
    /// Packet types this model does not know (the wireless setup messages,
    /// for the stand-in board in `WirelessBoard`): returns the replies.
    /// Called under the board's lock; must not call back into the board.
    public var extensionHandler: ((UInt8, [UInt8]) -> [Packet])?
    /// Flags added to every INFO, and the firmware version it reports.
    public var extraInfoFlags: BoardInfo.Flags = []
    public var reportedFirmware: (UInt8, UInt8, UInt8) = VirtualBoard.firmwareVersion
    /// The board INFO names, as a firmware image for it would: an
    /// ESP32-2432S028 image appends the board byte, a 2.4" one leaves it off.
    public var reportedBoard: BoardModel = .esp32_2432S024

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
    private var _scroll = 0
    private var _panelClockMHz = 40
    private var _calibration: TouchCalibration?
    private var timeSync: (unix: UInt32, tz: Int16, at: Double)?
    private var idleMinute = -1
    private var outbox: [UInt8] = []
    /// Earlier output at another line rate, not yet flushed.
    private var sentBefore: [(bytes: [UInt8], baud: Int)] = []
    // Line speed, as glance_proto's gp_speed_t: see docs/protocol.md section 9.
    private var _baud = Wire.baudRate
    private var switchedAt = 0.0
    private var onProbation = false
    // Base rate, as gp_speed_undecoded: the board follows the host.
    private var _base = Wire.baudRate
    private var baseLocked = false
    private var noisy = false
    private var noiseSince = 0.0
    private var noiseLast = 0.0
    /// False behaves like firmware before 0.3.2: 921600 is the only base rate.
    public var followsHostRate = true
    public static let huntDwell = 0.15
    public static let huntLocked = 1.0
    public static let huntStale = 1.5
    public static let speedProbation = 1.5
    public static let speedSilence = 2.5
    public static let offeredRates = [Wire.baudRate, 1_500_000, 2_000_000]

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

    /// The panel's frame memory, which DRAW addresses. It is what the panel
    /// shows unless a SCROLL is in effect: see `displayed`.
    public var framebuffer: [UInt16] { locked { fb } }
    /// The framebuffer as the panel receives it: RGB565, high byte first.
    public var framebufferBytes: [UInt8] { Pixels.bigEndianBytes(framebuffer) }
    /// The offset set by SCROLL: display column x shows memory column
    /// `(x + scrollOffset) mod width`.
    public var scrollOffset: Int { locked { _scroll } }
    /// The panel clock a host set with CONFIG key 6 (a real board's SPI
    /// bus; here only remembered).
    public var panelClockMHz: Int { locked { _panelClockMHz } }
    /// What the panel shows: frame memory, shifted sideways by the scroll offset.
    public var displayed: [UInt16] { locked { VirtualBoard.rotated(fb, by: _scroll, width: width) } }
    /// The screen as a bitmap, for showing the virtual board.
    public func snapshot() -> Bitmap { Pixels.bitmap(displayed, width: width, height: height) }

    /// `memory` as a panel shows it at scroll offset `offset`.
    public static func rotated(_ memory: [UInt16], by offset: Int, width: Int) -> [UInt16] {
        guard offset % width != 0 else { return memory }
        var out = memory
        let height = memory.count / width
        for y in 0..<height {
            let row = y * width
            for x in 0..<width { out[row + x] = memory[row + (x + offset) % width] }
        }
        return out
    }
    public var stats: Stats {
        locked {
            var s = _stats
            s.scroll = _scroll
            return s
        }
    }
    /// The rate the board's UART runs at.
    public var baudRate: Int { locked { _baud } }
    /// The rate the board listens for a host at.
    public var baseRate: Int { locked { _base } }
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
            let input = Array(bytes)
            let validBefore = validPackets
            for event in framer.push(input) {
                switch event {
                case .packet(let packet):
                    validPackets += 1
                    // A host that never heard the boot INFO (it went out at
                    // another rate) is told now, unless it is asking.
                    var announce = false
                    if hunted {
                        hunted = false
                        if case .hello = packet {} else { announce = !heardSinceBoot }
                    }
                    heardSinceBoot = true
                    changed = handle(packet) || changed
                    if announce { sendInfo(extra: .boot) }
                case .error(.malformed(let type)):
                    // Passed the CRC but too short for its type. Counted the
                    // way firmware/host/replay.c counts it.
                    validPackets += 1
                    noteValid()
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
            if !input.isEmpty, validPackets == validBefore { undecoded() }
        }
        flush()
        if changed { onChange?() }
    }

    private var validPackets = 0
    /// The base rate moved and no packet has been valid at the new one yet.
    private var hunted = false
    private var heardSinceBoot = false

    /// A packet passed its CRC (gp_speed_valid_packet). Under the lock.
    private func noteValid() {
        onProbation = false
        noisy = false
        if _baud == _base { baseLocked = true }
    }

    /// Bytes arrived and none made a valid packet (gp_speed_undecoded): the
    /// host is at another rate, so move to the next base rate once that has
    /// gone on long enough. Under the lock.
    private func undecoded() {
        guard followsHostRate, _baud == _base else { return }
        let now = clock()
        if !noisy || now - noiseLast > VirtualBoard.huntStale {
            noisy = true
            noiseSince = now
        }
        noiseLast = now
        guard now - noiseSince >= (baseLocked ? VirtualBoard.huntLocked : VirtualBoard.huntDwell) else { return }
        let rates = Wire.baseRates
        _base = rates[((rates.firstIndex(of: _base) ?? -1) + 1) % rates.count]
        baseLocked = false
        noisy = false
        hunted = true
        switchBaud(_base)
    }

    private var framerErrorsSeen = 0

    /// Runs under the lock. Returns true if the screen changed.
    private func handle(_ packet: Packet) -> Bool {
        lastValid = clock()
        noteValid()
        switch packet {
        case .hello(let version):
            _stats.hellos += 1
            incompatibleHost = version != Wire.protocolVersion
            errorsSinceAck = 0
            // A host that starts afresh knows nothing of a slide under way.
            let wasScrolled = _scroll != 0
            _scroll = 0
            sendInfo()
            return wasScrolled
        case .draw(let d):
            // RAW565, RLE565 and JPEG are decoded in full before anything is
            // drawn, as the firmware does. DEFLATE565 is drawn as it
            // inflates: a stream that goes wrong after its first window has
            // drawn the windows before the fault (`Pixels.drawn`).
            guard !incompatibleHost, supportsJPEG || d.encoding != .jpeg, supportsDeflate || d.encoding != .deflate565,
                  let drawn = Pixels.drawn(d, width: width, height: height) else {
                _stats.badDraws += 1
                errorsSinceAck += 1
                return false
            }
            if _isIdle {
                _isIdle = false
                _scroll = 0
                for i in fb.indices { fb[i] = 0 }
                sendInfo(extra: .idle)
            }
            Pixels.paste(drawn.pixels, into: &fb, at: d.rect, width: width)
            if drawn.complete {
                _stats.draws += 1
            } else {
                _stats.badDraws += 1
                errorsSinceAck += 1
            }
            return true
        case .scroll(let offset) where supportsScroll:
            _stats.other += 1
            guard !incompatibleHost, offset < width else {
                errorsSinceAck += 1
                return false
            }
            // The board's own screens are never scrolled.
            guard !_isIdle, offset != _scroll else { return false }
            _scroll = offset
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
            if key == ConfigKey.spiMHz.rawValue {
                if value == -1 { _panelClockMHz = 40 } else if value >= 10, value <= 80 { _panelClockMHz = Int(value) }
            }
            send(.log(level: 0, text: "config \(key)=\(value) saved"))
        case .reboot:
            _stats.other += 1
            rebootLocked()
            return true
        case .bye:
            _stats.other += 1
            enterIdle()
            if _baud != _base { switchBaud(_base) }
            // The next host may be another one: follow it at once.
            baseLocked = false
            noisy = false
            return true
        case .speed(let baud) where maxBaud > 0:
            _stats.other += 1
            let ok = Int(baud) == _base || (VirtualBoard.offeredRates.contains(Int(baud)) && Int(baud) <= max(maxBaud, Wire.baudRate))
            send(.speedReply(baud: baud, status: ok ? 0 : 1))
            if ok {
                // The reply leaves at the old rate, then the UART switches.
                switchBaud(Int(baud))
                onProbation = Int(baud) != _base
                switchedAt = clock()
            }
        default:
            _stats.other += 1
            if case .unknown(let type, let payload) = packet, let handler = extensionHandler {
                for reply in handler(type, payload) { send(reply) }
            }
        }
        return false
    }

    /// Sends a packet of the board's own accord (the stand-in's status reports).
    public func sendPacket(_ packet: Packet) {
        locked { send(packet) }
        flush()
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
        // A reset forgets the base rate: back to 921600.
        _base = Wire.baudRate
        baseLocked = false
        noisy = false
        hunted = false
        heardSinceBoot = false
        if _baud != Wire.baudRate { switchBaud(Wire.baudRate) }
        onProbation = false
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
            if _baud != _base {
                let late = onProbation ? now - switchedAt >= VirtualBoard.speedProbation : now - lastValid >= VirtualBoard.speedSilence
                if late {
                    switchBaud(_base)
                    onProbation = false
                }
            }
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
        _scroll = 0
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
        _scroll = 0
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
        info.firmwareVersion = reportedFirmware
        info.panel = PanelKind.virtual.rawValue
        info.touch = touchKind.rawValue
        info.uid = uid
        info.encodings = 0b0011 | (supportsJPEG ? 0b0100 : 0) | (supportsDeflate ? 0b1000 : 0)
        info.features = supportsScroll ? [.scroll] : []
        info.maxBaud = UInt32(max(0, maxBaud))
        info.board = reportedBoard.rawValue
        var flags = extra.union(extraInfoFlags)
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

    /// Changes the UART rate: output so far goes at the old rate, and a
    /// half-received packet is lost.
    private func switchBaud(_ baud: Int) {
        if !outbox.isEmpty { sentBefore.append((outbox, _baud)) }
        outbox.removeAll()
        _baud = baud
        framer = PacketFramer()
    }

    private func flush() {
        let chunks: [(bytes: [UInt8], baud: Int)] = locked {
            defer {
                outbox.removeAll(keepingCapacity: true)
                sentBefore.removeAll()
            }
            return sentBefore + (outbox.isEmpty ? [] : [(outbox, _baud)])
        }
        for c in chunks where !c.bytes.isEmpty {
            onSendAtBaud?(Data(c.bytes), c.baud)
            onSend?(Data(c.bytes))
        }
    }

    /// Feeds bytes that arrived on the line at `baud`: at another rate than
    /// the board's they arrive as garbage, as on a real UART.
    public func receive(_ bytes: Data, atBaud baud: Int) {
        if baud == baudRate { receive(bytes) } else { receive(VirtualBoardTransport.garble(bytes)) }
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

/// A `ByteTransport` whose far end is a `VirtualBoard`. It models the line
/// rate: bytes sent at one rate and received at another arrive as garbage,
/// and `faults` make chosen rates unusable, to test speed negotiation.
public final class VirtualBoardTransport: BaudSwitchable, @unchecked Sendable {
    /// Rates the modelled cable and USB bridge cannot carry.
    public struct Faults: Sendable {
        /// Above this rate bytes in both directions arrive damaged.
        public var maxWorkingBaud: Int?
        /// Above this rate only bytes from the board arrive damaged.
        public var maxWorkingBaudToHost: Int?
        /// `setBaudRate` throws for rates above this (a driver that refuses).
        public var maxHostBaud: Int?
        /// Rates the host's USB bridge accepts but does not really produce:
        /// bytes sent or received by the host at them are damaged (a CH340
        /// under macOS at 921600).
        public var deadHostRates: Set<Int> = []
        public init() {}
    }

    public var onReceive: ((Data) -> Void)?
    public var onClose: ((Error?) -> Void)?
    public let board: VirtualBoard
    public var faults = Faults()
    private let queue: DispatchQueue?
    private var timer: DispatchSourceTimer?
    private var toBoard: [(Data, Int)] = []
    private var toHost: [(Data, Int)] = []
    private var closed = false
    private var hostBaud = Wire.baudRate
    private let lock = NSLock()

    public struct RateRefused: Error {}

    init(board: VirtualBoard, queue: DispatchQueue?) {
        self.board = board
        self.queue = queue
        board.onSendAtBaud = { [weak self] data, baud in
            guard let self else { return }
            if let queue = self.queue {
                queue.async { if !self.isClosed { self.deliverToHost(data, baud) } }
            } else {
                self.lock.lock(); self.toHost.append((data, baud)); self.lock.unlock()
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

    public var baudRate: Int {
        lock.lock(); defer { lock.unlock() }
        return hostBaud
    }

    public func setBaudRate(_ rate: Int) throws {
        if let max = faults.maxHostBaud, rate > max { throw RateRefused() }
        lock.lock(); hostBaud = rate; lock.unlock()
    }

    /// What a UART makes of bytes sent at the wrong rate: no valid packet.
    static func garble(_ data: Data) -> Data {
        var out = Data()
        out.reserveCapacity(data.count)
        for (i, b) in data.enumerated() where i % 3 != 2 { out.append(b ^ 0x5A) }
        return out
    }

    private func damaged(_ data: Data, sentAt baud: Int, toHost: Bool) -> Bool {
        if let max = faults.maxWorkingBaud, baud > max { return true }
        if toHost, let max = faults.maxWorkingBaudToHost, baud > max { return true }
        return false
    }

    private func deliverToHost(_ data: Data, _ sentAt: Int) {
        let ok = sentAt == baudRate && !damaged(data, sentAt: sentAt, toHost: true) && !faults.deadHostRates.contains(baudRate)
        onReceive?(ok ? data : VirtualBoardTransport.garble(data))
    }

    private func deliverToBoard(_ data: Data, _ sentAt: Int) {
        // A rate the bridge does not really produce reaches the board as some
        // other rate: garbage whatever the board listens at.
        if faults.deadHostRates.contains(sentAt) {
            board.receive(VirtualBoardTransport.garble(data), atBaud: board.baudRate)
            return
        }
        let line = damaged(data, sentAt: sentAt, toHost: false) ? VirtualBoardTransport.garble(data) : data
        board.receive(line, atBaud: sentAt)
    }

    public func write(_ data: Data) {
        guard !isClosed else { return }
        let baud = baudRate
        if let queue {
            queue.async { [weak self] in self?.deliverToBoard(data, baud) }
        } else {
            lock.lock(); toBoard.append((data, baud)); lock.unlock()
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
            for (d, b) in down { deliverToBoard(d, b) }
            for (d, b) in up where !isClosed { deliverToHost(d, b) }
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
        board.onSendAtBaud = nil
        onClose?(nil)
    }
}
