import Foundation
import GlanceCore

/// The host side of one board link, on top of any `ByteTransport` (a serial
/// port or a `VirtualBoard`). It handshakes, paces frames on ACK, sends the
/// TIME heartbeat, resyncs after timeouts and resets, and turns TOUCH packets
/// into `TouchEvent`s. The app supplies the transport and `nextFrame`.
///
/// Threading: not internally synchronised. With a `queue`, transport
/// callbacks hop onto it and `start()` runs a timer there; then call every
/// other method on that queue too. Without a queue, the caller delivers
/// transport callbacks and calls `tick()` from one thread (tests do this).
public final class BoardSession {
    public enum State: Equatable, Sendable {
        /// Sending HELLO until the board answers with INFO.
        case connecting
        /// Handshake done; frames flow.
        case ready
        case closed
    }

    /// Counters for diagnostics and tests.
    public struct Stats: Equatable, Sendable {
        public var framesSent = 0
        public var bytesSent = 0
        public var fullFrames = 0
        public var acks = 0
        public var timeouts = 0
        public var handshakes = 0
        public var rxErrors = 0
        public var boardErrors = 0
    }

    /// Timing, from docs/protocol.md section 8.
    public struct Timing: Sendable {
        public var helloInterval = 0.5
        public var heartbeatInterval = 1.0
        /// ACK timeout is this plus the frame's transfer time.
        public var ackMargin = 1.0
        /// No packet from the board for this long while ready: resync.
        public var silenceTimeout = 5.0
        /// Timer period when `start()` runs one.
        public var tickInterval = 0.01
        public init() {}
    }

    // MARK: Configuration and callbacks

    /// Asked for a frame whenever the link can take one. Return nil when
    /// nothing changed; the session repeats the last frame itself when it
    /// needs a full repaint. The argument is `clock()`.
    public var nextFrame: ((Double) -> Bitmap?)?
    public var onTouch: ((TouchEvent) -> Void)?
    public var onButton: ((UInt8, Packet.ButtonEvent) -> Void)?
    public var onInfo: ((BoardInfo) -> Void)?
    public var onLight: ((UInt16) -> Void)?
    /// LOG packets and the plain-text boot log, one line per call.
    public var onLog: ((String) -> Void)?
    public var onStateChange: ((State) -> Void)?
    /// Unix time and timezone sent in the heartbeat.
    public var wallClock: () -> (unix: UInt32, tzMinutes: Int16) = {
        let now = Date()
        return (UInt32(clamping: Int64(now.timeIntervalSince1970)), Int16(clamping: TimeZone.current.secondsFromGMT(for: now) / 60))
    }
    public var timing = Timing()
    /// Send photographic regions as JPEG when the board can decode it.
    public var allowJPEG = true

    // MARK: State

    public private(set) var state: State = .connecting {
        didSet { if state != oldValue { onStateChange?(state) } }
    }
    public private(set) var info: BoardInfo?
    public private(set) var stats = Stats()
    /// Settings re-sent after every handshake.
    public private(set) var backlight: UInt8 = 255
    public private(set) var led: (r: UInt8, g: UInt8, b: UInt8) = (0, 0, 0)
    public private(set) var flipped: Bool?

    public let transport: ByteTransport
    public let encoder: FrameEncoder
    private let queue: DispatchQueue?
    private let clock: () -> Double
    private var framer = PacketFramer()
    private var timer: DispatchSourceTimer?
    private var lastHello = -Double.infinity
    private var lastHeartbeat = -Double.infinity
    private var lastHeard = 0.0
    private var seq: UInt16 = 0
    private var inFlight: (seq: UInt16, deadline: Double, full: Bool, sentAt: Double, frame: EncodedFrame)?
    private var lastFrame: Bitmap?
    private var needsFull = true

    /// - Parameters:
    ///   - queue: serial queue for transport callbacks and the timer; nil to
    ///     drive the session by hand.
    ///   - clock: seconds, monotonic, on the same clock as the deck's
    ///     `RenderContext.time` (touch events carry it).
    public init(transport: ByteTransport, queue: DispatchQueue? = nil,
                clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.transport = transport
        self.queue = queue
        self.clock = clock
        self.encoder = FrameEncoder()
        transport.onReceive = { [weak self] data in
            guard let self else { return }
            if let queue = self.queue { queue.async { self.receive(data) } } else { self.receive(data) }
        }
        transport.onClose = { [weak self] _ in
            guard let self else { return }
            if let queue = self.queue { queue.async { self.closed() } } else { self.closed() }
        }
    }

    deinit { timer?.cancel() }

    /// Starts the handshake, and the timer when there is a queue.
    public func start() {
        guard state != .closed else { return }
        lastHeard = clock()
        sendHello()
        if let queue, timer == nil {
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + timing.tickInterval, repeating: timing.tickInterval)
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
        }
    }

    /// Drives retries, timeouts, the heartbeat and frame pacing.
    public func tick() {
        let now = clock()
        switch state {
        case .closed:
            return
        case .connecting:
            if now - lastHello >= timing.helloInterval { sendHello() }
        case .ready:
            if let f = inFlight, now >= f.deadline {
                stats.timeouts += 1
                log("no ACK for frame \(f.seq); resyncing")
                resync()
                return
            }
            if now - lastHeard >= timing.silenceTimeout {
                stats.timeouts += 1
                log("board silent for \(Int(timing.silenceTimeout)) s; resyncing")
                resync()
                return
            }
            if now - lastHeartbeat >= timing.heartbeatInterval { sendTime() }
            pumpFrame()
        }
    }

    /// Forces the next frame to be sent in full.
    public func requestFullRepaint() {
        needsFull = true
        if state == .ready { pumpFrame() }
    }

    public func setBacklight(_ level: UInt8) {
        backlight = level
        if state == .ready { send(.backlight(level)) }
    }

    public func setLED(r: UInt8, g: UInt8, b: UInt8) {
        led = (r, g, b)
        if state == .ready { send(.led(r: r, g: g, b: b)) }
    }

    /// Turns the picture 180 degrees on the board. nil leaves the board's
    /// own stored setting alone.
    public func setFlipped(_ flipped: Bool?) {
        self.flipped = flipped
        if state == .ready, let flipped { send(.rotate(flipped: flipped)) }
        // The board answers a real change with INFO(idle) and the session
        // repaints; nothing else to do here.
    }

    /// Sends any packet (calibration, config, reboot). For bring-up tools.
    public func send(_ packet: Packet) {
        guard state != .closed else { return }
        let bytes = packet.encoded()
        stats.bytesSent += bytes.count
        transport.write(Data(bytes))
    }

    /// Tells the board to show its idle screen, then closes the transport.
    public func close() {
        guard state != .closed else { return }
        send(.bye)
        transport.close()
        closed()
    }

    // MARK: - Internals

    private func closed() {
        timer?.cancel()
        timer = nil
        state = .closed
    }

    private func sendHello() {
        lastHello = clock()
        // Delimiters flush whatever half-packet the board may be holding.
        let bytes: [UInt8] = [0, 0, 0, 0] + Packet.hello(version: Wire.protocolVersion).encoded()
        stats.bytesSent += bytes.count
        transport.write(Data(bytes))
    }

    private func resync() {
        state = .connecting
        inFlight = nil
        needsFull = true
        encoder.invalidate()
        sendHello()
    }

    private func sendTime() {
        lastHeartbeat = clock()
        let t = wallClock()
        send(.time(unix: t.unix, tzMinutes: t.tzMinutes))
    }

    private func receive(_ data: Data) {
        guard state != .closed else { return }
        for event in framer.push(data) {
            switch event {
            case .packet(let packet):
                lastHeard = clock()
                handle(packet)
            case .error:
                stats.rxErrors += 1
            case .text(let text):
                for line in text.split(whereSeparator: \.isNewline) { log(String(line)) }
            }
        }
    }

    private func handle(_ packet: Packet) {
        switch packet {
        case .info(let info):
            self.info = info
            onInfo?(info)
            if info.protocolVersion != Wire.protocolVersion {
                log("board speaks protocol \(info.protocolVersion), this host \(Wire.protocolVersion); update the firmware")
                state = .connecting
                return
            }
            if state != .ready || info.flags.contains(.boot) {
                // First answer, or the board reset: handshake (again).
                becomeReady(info)
            } else if info.flags.contains(.idle), inFlight?.full != true {
                // The board left its idle screen and cleared it while a
                // partial frame was arriving. A full frame in flight already
                // repaints everything.
                needsFull = true
                pumpFrame()
            }
        case .ack(let seq, let errors):
            guard state == .ready, let f = inFlight, f.seq == seq else { return }
            stats.acks += 1
            inFlight = nil
            encoder.noteDelivered(f.frame, seconds: clock() - f.sentAt)
            if errors > 0 {
                stats.boardErrors += Int(errors)
                needsFull = true
            }
            pumpFrame()
        case .touch(let phase, let x, let y, _, _):
            onTouch?(TouchEvent(phase, Point(x, y), time: clock()))
        case .button(let id, let event):
            onButton?(id, event)
        case .light(let level):
            onLight?(level)
        case .log(_, let text):
            log(text)
        default:
            break
        }
    }

    private func becomeReady(_ info: BoardInfo) {
        stats.handshakes += 1
        encoder.allowRLE = info.supports(.rle565)
        encoder.allowJPEG = allowJPEG && info.supports(.jpeg)
        inFlight = nil
        needsFull = true
        encoder.invalidate()
        state = .ready
        lastHeard = clock()
        sendTime()
        send(.backlight(backlight))
        send(.led(r: led.r, g: led.g, b: led.b))
        if let flipped { send(.rotate(flipped: flipped)) }
        pumpFrame()
    }

    private func pumpFrame() {
        guard state == .ready, inFlight == nil else { return }
        let now = clock()
        var bitmap = nextFrame?(now)
        if bitmap == nil, needsFull { bitmap = lastFrame }
        let nextSeq = seq &+ 1
        let frame: EncodedFrame
        var wasFull = false
        if let bitmap {
            lastFrame = bitmap
            if needsFull { encoder.invalidate() }
            wasFull = encoder.lastSent == nil
            guard let f = encoder.encodeFrame(bitmap, seq: nextSeq, time: now) else { return }
            frame = f
        } else if let f = encoder.refinementFrame(seq: nextSeq, time: now) {
            // Nothing new to show: sharpen pictures that stopped moving.
            frame = f
        } else {
            return
        }
        seq = nextSeq
        needsFull = false
        if wasFull { stats.fullFrames += 1 }
        stats.framesSent += 1
        stats.bytesSent += frame.bytes.count
        inFlight = (nextSeq, now + timing.ackMargin + frame.transferTime, wasFull, now, frame)
        transport.write(Data(frame.bytes))
    }

    private func log(_ line: String) {
        onLog?(line)
    }
}
