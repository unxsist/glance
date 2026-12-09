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
        /// Line speed switches that held, and attempts that fell back.
        public var speedSwitches = 0
        public var speedFallbacks = 0
        /// Times the session moved to another base rate looking for the board.
        public var baseRateHops = 0
        /// Page slides the panel scrolled itself, the steps they took, and
        /// slides given up half way (an error, a lost link).
        public var slides = 0
        public var slideSteps = 0
        public var slidesAbandoned = 0
    }

    /// How a page slide is paced (docs/protocol.md, section 5.1).
    ///
    /// A slide is planned in steps, not along a curve in time: the line is
    /// busy for the whole slide, so its length is the page's own time on
    /// the line and in the board plus a fixed cost for every step, and the
    /// number of steps is what fits in `duration`. The strips start wide
    /// and narrow evenly down to `minimumStep`, which is an ease-out the
    /// link can actually carry (a curve that starts at twice its average
    /// speed asks for more columns a second than 2 Mbaud delivers, and
    /// gets one huge first step instead). The plan is made again at every
    /// step from the clock, so a step that came late is made up for.
    public struct SlideSettings: Sendable {
        /// Seconds a slide aims to last.
        public var duration = 0.24
        /// A link too slow for this many steps in `duration` takes longer
        /// instead of sliding in a few big jumps.
        public var minimumSteps = 12
        /// Narrowest strip, in columns.
        public var minimumStep = 4
        /// First guess at the seconds a step costs whatever its width (the
        /// turnaround at both ends, the SCROLL, the ACK). The session
        /// learns the real cost from the steps it sends.
        public var stepOverhead = 0.004
        public init() {}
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
        /// SPEED: how long to wait for the board's reply.
        public var speedReplyTimeout = 0.5
        /// After switching: how long the board has to answer HELLO at the
        /// new rate before the host goes back to 921600.
        public var speedVerifyTimeout = 1.0
        /// At a fast rate, how long resync HELLOs go unanswered before the
        /// host falls back to 921600 (the board falls back by itself after
        /// 2.5 s without a valid packet).
        public var speedResyncTimeout = 1.5
        /// How long HELLOs go unanswered at a base rate before the next one
        /// is tried. Longer than the board needs to go round all of them.
        public var baseRateDwell = 1.5
        /// The same for a rate the board has answered at on this connection:
        /// long enough for the board to restart.
        public var baseRateKeep = 4.0
        /// HELLO period while looking for the board's rate; the board moves
        /// on after 150 ms of bytes it cannot read.
        public var huntHelloInterval = 0.1
        /// After two rounds without an answer (no board, or one with older
        /// firmware) the search goes on at the ordinary HELLO pace, with
        /// this much time per rate.
        public var baseRateSlowDwell = 3.0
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
    /// Packets the session itself does not act on (NET_STATUS and other
    /// extensions arrive as `.unknown`).
    public var onOtherPacket: ((Packet) -> Void)?
    public var onStateChange: ((State) -> Void)?
    /// The board acknowledged a frame (it is on the panel); the argument is
    /// `clock()`. A wall of boards uses it to keep them in step.
    public var onFrameAcknowledged: ((Double) -> Void)?
    /// Unix time and timezone sent in the heartbeat.
    public var wallClock: () -> (unix: UInt32, tzMinutes: Int16) = {
        let now = Date()
        return (UInt32(clamping: Int64(now.timeIntervalSince1970)), Int16(clamping: TimeZone.current.secondsFromGMT(for: now) / 60))
    }
    public var timing = Timing()
    /// Send photographic regions as JPEG when the board can decode it.
    public var allowJPEG = true
    /// Send rectangles as DEFLATE565 where that is smaller, when the board
    /// can decode it (firmware 0.4+).
    public var allowDeflate = true
    /// Count what inflating costs the board when choosing between DEFLATE565
    /// and run-length coding (`DeflateCost`, `FrameEncoder.deflateHandicap`).
    public var weighsDeflateCost = true
    /// Let the panel scroll page slides itself when the board can (firmware
    /// 0.5+, `slide(to:direction:)`).
    public var allowSlide = true
    public var slideSettings = SlideSettings()
    /// During a slide, after each step the board acknowledged: the picture
    /// its panel shows now (the old page leaving, the new one following).
    public var onSlideFrame: ((Bitmap) -> Void)?
    /// A slide ended, whole or given up; frames flow as usual again.
    public var onSlideEnd: (() -> Void)?
    /// Line rates to try after the handshake, fastest first (docs/protocol.md
    /// section 9). Empty: stay at the base rate. Only rates the board offers
    /// are tried, and only on a transport that can switch.
    public var fasterRates: [Int] = []
    /// Called when a faster rate is settled: true once the board answered
    /// at it, false when an attempt failed at a rate that never carried
    /// anything on this connection (so the owner need not try it again).
    public var onFasterRate: ((Int, Bool) -> Void)?
    private var attemptedRate: Int?
    private var provenRates: Set<Int> = []
    /// Base rates to look for the board at when it does not answer, in order
    /// (docs/protocol.md section 9). Some USB bridges and drivers cannot do
    /// 921600 (a CH340 under macOS); the board follows the host to the rate
    /// it sends HELLO at. One entry: stay there. Only on a transport that
    /// can switch rate.
    public var baseRates: [Int] = Wire.baseRates
    /// The base rate to start at, when one is known to work on this port.
    /// Set before `start()`.
    public var preferredBaseRate: Int?
    /// The board answered at this base rate (so it can be remembered).
    public var onBaseRate: ((Int) -> Void)?
    /// Failed attempts before the session stops trying faster rates.
    public var maxSpeedStrikes = 2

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

    /// A page slide under way.
    private struct Slide {
        var target: Bitmap
        var pixels: [UInt16]
        /// The page that is leaving, for `onSlideFrame`.
        var from: Bitmap?
        /// `.left`: the new page enters from the right.
        var direction: Direction
        /// Columns of the new page in the board's frame memory, counting
        /// the step in flight.
        var columns = 0
        var steps = 0
        var stepWidth = 0
        var startedAt: Double
        /// Seconds this slide aims to last.
        var duration: Double
        /// A newer slide is waiting: finish in one step.
        var hurry = false
    }
    private var slide: Slide?
    /// A slide asked for and not started yet (a frame or an earlier slide
    /// is still on its way).
    private var waitingSlide: (bitmap: Bitmap, direction: Direction)?
    /// Seconds a slide step costs, fixed and per column, as learned from
    /// the ACKs of earlier steps at this line rate.
    private var slideCost: (fixed: Double, perColumn: Double)?
    /// The scroll offset last sent to the board. Zero except during a slide
    /// (and after one was given up, until the next frame puts it back).
    public private(set) var scrollOffset = 0
    /// Seconds from writing a frame that repaints most of the screen to
    /// its ACK, as lately measured; nil until one went. A transition the
    /// host renders can draw each frame for the moment it will be on the
    /// panel instead of the moment it was made (`Deck.transitionLead`).
    public private(set) var largeFrameSeconds: Double?
    /// Steps and seconds of the last slide that ran to its end.
    public private(set) var lastSlide: (steps: Int, seconds: Double)?

    /// Where speed negotiation stands.
    enum SpeedPhase: Equatable {
        /// Nothing going on (at whatever rate `lineRate` says).
        case idle
        /// SPEED sent at the default rate; waiting for SPEED_REPLY.
        case requested(baud: Int, deadline: Double)
        /// Both ends switched; HELLO sent at the new rate, waiting for INFO.
        case verifying(baud: Int, deadline: Double, nextHello: Double)
    }
    private(set) var speedPhase = SpeedPhase.idle
    private var speedStrikes = 0
    /// Rates already tried on this connection (failed or refused).
    private var ratesTried: Set<Int> = []
    private var connectingSince = 0.0
    /// The line rate both ends agreed on.
    public private(set) var lineRate = Wire.baudRate {
        // What a slide step costs was learned at the old rate.
        didSet { if lineRate != oldValue { slideCost = nil } }
    }
    /// The rate the board is reached at before any SPEED: 921600 unless this
    /// port cannot do it.
    public private(set) var baseRate = Wire.baudRate
    /// When the session last heard a valid packet at the base rate, or
    /// started waiting there.
    private var baseSince = 0.0
    /// The board has answered at `baseRate` on this connection.
    private var baseWorked = false
    /// Hops since the board last answered.
    private var baseHops = 0
    /// Recent frame size (bytes, not counting refinements), smoothed.
    private var frameBytes: Double?

    /// A frame is on its way and not acknowledged yet.
    public var isFrameInFlight: Bool { inFlight != nil }

    /// Frames per second the link could carry for frames like the recent
    /// ones, from the measured delivery rate; nil until measured. A source
    /// of moving pictures need not produce frames faster than this.
    public var capacityFPS: Double? {
        guard let rate = encoder.linkRate, let size = frameBytes, size > 0 else { return nil }
        return rate / size
    }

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
        baseSince = lastHeard
        if let rate = preferredBaseRate, rate != baseRate, baseRates.contains(rate),
           let line = transport as? BaudSwitchable, (try? line.setBaudRate(rate)) != nil {
            baseRate = rate
            lineRate = rate
        }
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
            if lineRate != baseRate {
                if now - connectingSince >= timing.speedResyncTimeout { speedFailed("no answer at \(lineRate) baud") }
            } else if huntsBaseRate, now - baseSince >= (baseWorked ? timing.baseRateKeep : searchingSlowly ? timing.baseRateSlowDwell : timing.baseRateDwell) {
                tryNextBaseRate()
            }
            let interval = huntsBaseRate && !searchingSlowly ? min(timing.helloInterval, timing.huntHelloInterval) : timing.helloInterval
            if now - lastHello >= interval { sendHello() }
        case .ready:
            switch speedPhase {
            case .idle:
                break
            case .requested(let baud, let deadline):
                if now >= deadline {
                    // No reply: the board may have switched anyway and will
                    // come back by itself; frames resume at the default rate.
                    speedFailed("no reply to SPEED \(baud)")
                }
                return
            case .verifying(let baud, let deadline, let nextHello):
                if now >= deadline {
                    speedFailed("no INFO at \(baud) baud")
                } else if now >= nextHello {
                    speedPhase = .verifying(baud: baud, deadline: deadline, nextHello: now + timing.helloInterval / 2)
                    sendHello()
                }
                return
            }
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

    /// Sends a frame now if the link is free and there is one to send. The
    /// timer does this every tick; a caller that has just made a frame
    /// saves the wait.
    public func pump() { pumpFrame() }

    // MARK: Page slides

    /// A slide asked for now would be scrolled by the panel: the board says
    /// it can (firmware 0.5+), it is allowed, and the host knows what the
    /// panel shows.
    public var canSlide: Bool {
        guard state == .ready, allowSlide, info?.features.contains(.scroll) == true, speedPhase == .idle else { return false }
        return slide != nil || (!needsFull && encoder.lastSent != nil && scrollOffset == 0)
    }

    public var isSliding: Bool { slide != nil || waitingSlide != nil }

    /// Slides to a new page by scrolling the panel (docs/protocol.md,
    /// section 5.1): `bitmap` is written into the board's frame memory a
    /// strip of columns at a time, and the panel's scroll offset follows
    /// right behind, so the old page leaves as the new one comes in at a
    /// step per frame instead of a whole screen per frame. `.left` brings
    /// the new page in from the right, `.right` from the left.
    ///
    /// `nextFrame` is not asked for anything until the slide is over; the
    /// frame it returns then is diffed against `bitmap`. A slide asked for
    /// during another one makes that one finish in a single step first.
    ///
    /// False (and nothing happens) when `canSlide` is false or the
    /// direction is not sideways: send the page as an ordinary frame then.
    @discardableResult
    public func slide(to bitmap: Bitmap, direction: Direction) -> Bool {
        guard canSlide, direction == .left || direction == .right,
              bitmap.width == encoder.width, bitmap.height == encoder.height else { return false }
        waitingSlide = (bitmap, direction)
        slide?.hurry = true
        pumpFrame()
        return true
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
        // The board goes back to its base rate on BYE.
        send(.bye)
        transport.close()
        closed()
    }

    // MARK: - Internals

    private func closed() {
        timer?.cancel()
        timer = nil
        state = .closed
        dropSlides()
    }

    private func sendHello() {
        lastHello = clock()
        // Delimiters flush whatever half-packet the board may be holding.
        let bytes: [UInt8] = [0, 0, 0, 0] + Packet.hello(version: Wire.protocolVersion).encoded()
        stats.bytesSent += bytes.count
        transport.write(Data(bytes))
    }

    private func resync() {
        if state != .connecting {
            connectingSince = clock()
            baseSince = connectingSince
        }
        state = .connecting
        inFlight = nil
        needsFull = true
        encoder.invalidate()
        dropSlides()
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
                if lineRate == baseRate { baseSince = lastHeard }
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
            if case .verifying(let baud, _, _) = speedPhase {
                // The board answered at the new rate: both ends agree.
                speedPhase = .idle
                lineRate = baud
                weighDeflate()
                stats.speedSwitches += 1
                attemptedRate = nil
                provenRates.insert(baud)
                onFasterRate?(baud, true)
                log("line now at \(baud) baud")
                if !info.flags.contains(.boot) {
                    pumpFrame()
                    return
                }
            }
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
            onFrameAcknowledged?(clock())
            if errors > 0 {
                stats.boardErrors += Int(errors)
                needsFull = true
            }
            if slide != nil {
                slideStepAcknowledged(errors: Int(errors), seconds: clock() - f.sentAt)
            } else if errors == 0, f.frame.rects.reduce(0, { $0 + $1.w * $1.h }) * 2 >= encoder.width * encoder.height {
                let seconds = clock() - f.sentAt
                largeFrameSeconds = largeFrameSeconds.map { $0 * 0.5 + seconds * 0.5 } ?? seconds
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
        case .speedReply(let baud, let status):
            guard case .requested(let wanted, _) = speedPhase, Int(baud) == wanted else { return }
            if status != 0 {
                log("board does not offer \(baud) baud")
                ratesTried.insert(wanted)
                speedPhase = .idle
                if !requestFasterRate() { pumpFrame() }
                return
            }
            // The board has switched (its reply was the last thing at the
            // old rate). Follow, and check with HELLO at the new rate.
            do {
                try (transport as? BaudSwitchable)?.setBaudRate(wanted)
            } catch {
                speedFailed("this port cannot run at \(wanted) baud")
                return
            }
            let now = clock()
            speedPhase = .verifying(baud: wanted, deadline: now + timing.speedVerifyTimeout, nextHello: now + timing.helloInterval / 2)
            sendHello()
        default:
            onOtherPacket?(packet)
        }
    }

    private func becomeReady(_ info: BoardInfo) {
        stats.handshakes += 1
        if lineRate == baseRate, !baseWorked {
            baseWorked = true
            if baseHops > 0 || baseRate != Wire.baudRate { log("board answers at \(baseRate) baud") }
            baseHops = 0
            onBaseRate?(baseRate)
        }
        encoder.allowRLE = info.supports(.rle565)
        encoder.allowJPEG = allowJPEG && info.supports(.jpeg)
        encoder.allowDeflate = allowDeflate && info.supports(.deflate565)
        weighDeflate()
        inFlight = nil
        needsFull = true
        encoder.invalidate()
        // HELLO put the board's scroll offset back to 0.
        dropSlides()
        scrollOffset = 0
        state = .ready
        lastHeard = clock()
        sendTime()
        send(.backlight(backlight))
        send(.led(r: led.r, g: led.g, b: led.b))
        if let flipped { send(.rotate(flipped: flipped)) }
        if !requestFasterRate() { pumpFrame() }
    }

    // MARK: - Line speed

    /// Asks the board for the fastest rate left to try. False when there is
    /// none (frames go on at the current rate).
    @discardableResult
    private func requestFasterRate() -> Bool {
        guard speedPhase == .idle, state == .ready, inFlight == nil, lineRate == baseRate,
              speedStrikes < maxSpeedStrikes, let info, info.maxBaud > 0,
              transport is BaudSwitchable else { return false }
        guard let rate = fasterRates.first(where: { $0 > baseRate && $0 <= Int(info.maxBaud) && !ratesTried.contains($0) }) else {
            return false
        }
        ratesTried.insert(rate)
        attemptedRate = rate
        speedPhase = .requested(baud: rate, deadline: clock() + timing.speedReplyTimeout)
        log("asking the board for \(rate) baud")
        send(.speed(baud: UInt32(rate)))
        return true
    }

    /// An attempt (or a fast line) failed: back to the base rate on this
    /// end, a strike, and a fresh handshake. The board returns to its base
    /// rate on its own once it stops receiving valid packets.
    private func speedFailed(_ why: String) {
        speedStrikes += 1
        stats.speedFallbacks += 1
        speedPhase = .idle
        if lineRate != baseRate { ratesTried.insert(lineRate) }
        if let rate = attemptedRate ?? (lineRate != baseRate ? lineRate : nil), !provenRates.contains(rate) {
            onFasterRate?(rate, false)
        }
        attemptedRate = nil
        lineRate = baseRate
        try? (transport as? BaudSwitchable)?.setBaudRate(baseRate)
        log("\(why); back to \(baseRate) baud" + (speedStrikes >= maxSpeedStrikes ? ", not trying faster rates again" : ""))
        resync()
        baseSince = clock()
    }

    // MARK: - Base rate

    /// Whether the session looks for the board at other base rates when it
    /// does not answer.
    private var huntsBaseRate: Bool { baseRates.count > 1 && transport is BaudSwitchable }
    /// Nothing answered in two rounds: keep looking, but gently.
    private var searchingSlowly: Bool { baseHops >= 2 * baseRates.count }

    /// No answer at this base rate for long enough: send HELLO at the next.
    /// The board hears bytes it cannot read and comes along (firmware 0.3.2
    /// and later; older firmware only ever listens at 921600).
    private func tryNextBaseRate() {
        let now = clock()
        baseSince = now
        guard let line = transport as? BaudSwitchable else { return }
        let start = baseRates.firstIndex(of: baseRate) ?? -1
        // The next rate this port accepts.
        for step in 1...baseRates.count {
            let next = baseRates[(start + step) % baseRates.count]
            if next == baseRate { break }
            guard (try? line.setBaudRate(next)) != nil else { continue }
            if baseHops < baseRates.count {
                log("no answer at \(baseRate) baud; trying \(next)")
            } else if baseHops == baseRates.count {
                log("no board answers on this port at any rate; still looking")
            }
            baseHops += 1
            stats.baseRateHops += 1
            baseRate = next
            lineRate = next
            baseWorked = false
            ratesTried.removeAll()
            framer = PacketFramer()
            sendHello()
            return
        }
    }

    /// DEFLATE565 against run-length coding, with what inflating costs this
    /// board at this line rate.
    private func weighDeflate() {
        guard weighsDeflateCost, let info else {
            encoder.deflateHandicap = (0, 0)
            return
        }
        encoder.deflateHandicap = DeflateCost.of(firmware: info.firmwareVersion).handicap(bytesPerSecond: Double(lineRate) / 10)
    }

    // MARK: - Page slides

    /// Forgets slides when the link starts over. The page they were going
    /// to is what the full repaint shows.
    private func dropSlides() {
        let was = slide != nil || waitingSlide != nil
        if let s = slide {
            lastFrame = s.target
            stats.slidesAbandoned += 1
        }
        if let w = waitingSlide { lastFrame = w.bitmap }
        slide = nil
        waitingSlide = nil
        if was { onSlideEnd?() }
    }

    /// Gives up the slide under way: the next frame puts the scroll offset
    /// back and repaints the page it was going to.
    private func abandonSlide() {
        guard let s = slide else { return }
        lastFrame = s.target
        slide = nil
        needsFull = true
        stats.slidesAbandoned += 1
        if waitingSlide == nil { onSlideEnd?() }
    }

    private func slideStepAcknowledged(errors: Int, seconds: Double) {
        guard let s = slide else { return }
        if errors > 0 {
            // The board dropped part of a step: its frame memory is no
            // longer what the slide assumes.
            log("slide: board reported \(errors) error\(errors == 1 ? "" : "s"); repainting")
            abandonSlide()
            return
        }
        if s.stepWidth > 0, seconds > 0 {
            // Narrow strips compress worse than wide ones and the line's
            // share differs from page to page: nudge both parts of the
            // estimate towards what this step took.
            var cost = slideStepCost
            let predicted = cost.fixed + cost.perColumn * Double(s.stepWidth)
            let gain = 1 + 0.3 * (max(0.25, min(4, seconds / predicted)) - 1)
            cost.fixed *= gain
            cost.perColumn *= gain
            slideCost = cost
        }
        if let onSlideFrame, let picture = slidePicture(s) { onSlideFrame(picture) }
        guard s.columns >= encoder.width else { return }
        // The offset is back at 0 and frame memory holds the new page.
        encoder.adopt(s.target)
        lastFrame = s.target
        stats.slides += 1
        stats.slideSteps += s.steps
        lastSlide = (s.steps, clock() - s.startedAt)
        slide = nil
        if waitingSlide == nil { onSlideEnd?() }
    }

    /// What the panel shows with `columns` columns of the new page in.
    private func slidePicture(_ s: Slide) -> Bitmap? {
        guard let from = s.from, from.width == s.target.width, from.height == s.target.height else { return nil }
        return BoardSession.slidePicture(from: from, to: s.target, columns: s.columns, direction: s.direction)
    }

    /// A page slide part way: `columns` columns of `to` have come in (from
    /// the right for `.left`, from the left for `.right`) and pushed as many
    /// of `from` out at the other side. The bitmaps are the same size.
    public static func slidePicture(from: Bitmap, to: Bitmap, columns: Int, direction: Direction) -> Bitmap {
        let w = from.width, n = max(0, min(w, columns))
        if n >= w { return to }
        let out = Bitmap(width: w, height: from.height)
        for y in 0..<from.height {
            let row = y * w
            for x in 0..<w {
                if direction == .left {
                    out.pixels[row + x] = x < w - n ? from.pixels[row + x + n] : to.pixels[row + x - (w - n)]
                } else {
                    out.pixels[row + x] = x < n ? to.pixels[row + x + w - n] : from.pixels[row + x - n]
                }
            }
        }
        return out
    }

    /// What a step costs: learned, or a first guess of about 45 bytes a
    /// column on the line and 0.14 ms for the board to inflate and show
    /// 240 pixels.
    private var slideStepCost: (fixed: Double, perColumn: Double) {
        slideCost ?? (slideSettings.stepOverhead, 450 / Double(lineRate) + 0.000_14)
    }

    /// Columns for the next strip. With `n` steps left for the remaining
    /// `r` columns, widths that narrow evenly down to the minimum `m` start
    /// at `2r / n - m`; `n` is what the time left allows.
    private func slideStepWidth(_ s: Slide, now: Double) -> Int {
        let remaining = encoder.width - s.columns
        let cost = slideStepCost
        let minimum = max(1, slideSettings.minimumStep)
        let elapsed = s.steps == 0 ? 0 : now - s.startedAt
        let left = s.duration - elapsed - cost.perColumn * Double(remaining)
        // Running late does not collapse the rest into one jump: the slide
        // keeps `minimumSteps` to the page and ends later instead.
        let fewest = max(1, Double(slideSettings.minimumSteps) * Double(remaining) / Double(encoder.width))
        let fits = left / max(0.000_5, cost.fixed)
        let steps = min(Double(remaining) / Double(minimum), max(fewest, fits))
        var w = fits < fewest ? Int((Double(remaining) / steps).rounded()) : Int((2 * Double(remaining) / steps).rounded()) - minimum
        w = max(minimum, min(remaining, w))
        // Never leave a sliver for a step of its own.
        if remaining - w < minimum { w = remaining }
        return w
    }

    /// Sends the next step of a slide, or starts the one that is waiting.
    /// False when no slide is running: an ordinary frame may go.
    private func pumpSlide(now: Double) -> Bool {
        if slide == nil {
            guard let w = waitingSlide else { return false }
            waitingSlide = nil
            guard allowSlide, !needsFull, encoder.lastSent != nil, scrollOffset == 0 else {
                // What the panel shows is not known (an error on the frame
                // before): the new page goes as the full repaint.
                lastFrame = w.bitmap
                onSlideEnd?()
                return false
            }
            let cost = slideStepCost
            let needed = cost.perColumn * Double(encoder.width) + Double(slideSettings.minimumSteps) * cost.fixed
            slide = Slide(target: w.bitmap, pixels: Pixels.rgb565(w.bitmap), from: lastFrame, direction: w.direction, startedAt: now,
                          duration: max(slideSettings.duration, needed))
        }
        guard var s = slide else { return false }
        if needsFull {
            abandonSlide()
            return false
        }
        let width = encoder.width
        let w = s.hurry ? width - s.columns : slideStepWidth(s, now: now)
        // Left: the new page's columns go into frame memory left to right
        // and the offset follows the written front, so column c of the new
        // page ends in memory column c and the offset at 320, which is 0.
        // Right is the mirror image: right to left, the offset counting
        // down from 320.
        let rect = Rect(s.direction == .left ? s.columns : width - s.columns - w, 0, w, encoder.height)
        let done = s.columns + w
        let offset = s.direction == .left ? done % width : width - done
        // DRAW first, SCROLL right behind it: see docs/protocol.md 5.1.
        let nextSeq = seq &+ 1
        guard let frame = encoder.frame(encoder.commands(for: rect, in: s.pixels), rects: [rect], seq: nextSeq,
                                        after: [.scroll(offset: offset)]) else { return false }
        s.columns = done
        s.steps += 1
        s.stepWidth = w
        slide = s
        seq = nextSeq
        scrollOffset = offset
        stats.framesSent += 1
        stats.bytesSent += frame.bytes.count
        let transfer = frame.transferTime * Double(Wire.baudRate) / Double(min(lineRate, Wire.baudRate))
        inFlight = (nextSeq, now + timing.ackMargin + transfer, false, now, frame)
        transport.write(Data(frame.bytes))
        return true
    }

    private func pumpFrame() {
        guard state == .ready, inFlight == nil, speedPhase == .idle else { return }
        let now = clock()
        if pumpSlide(now: now) { return }
        // A slide that was given up left the panel scrolled: put it back
        // with the repaint.
        if scrollOffset != 0 { needsFull = true }
        var bitmap = nextFrame?(now)
        // Making the frame may have started a slide (the page it shows).
        guard inFlight == nil else { return }
        if bitmap == nil, needsFull { bitmap = lastFrame }
        let nextSeq = seq &+ 1
        var frame: EncodedFrame?
        var wasFull = false
        if let bitmap {
            lastFrame = bitmap
            if needsFull { encoder.invalidate() }
            wasFull = encoder.lastSent == nil
            frame = encoder.encodeFrame(bitmap, seq: nextSeq, time: now, before: scrollOffset != 0 ? [.scroll(offset: 0)] : [])
        }
        if frame == nil {
            // Nothing new to show: sharpen pictures that stopped moving.
            frame = encoder.refinementFrame(seq: nextSeq, time: now)
        }
        guard let frame else { return }
        if !frame.isRefinement {
            let n = Double(frame.bytes.count)
            frameBytes = frameBytes.map { $0 * 0.7 + n * 0.3 } ?? n
        }
        seq = nextSeq
        needsFull = false
        if bitmap != nil { scrollOffset = 0 }
        if wasFull { stats.fullFrames += 1 }
        stats.framesSent += 1
        stats.bytesSent += frame.bytes.count
        // The deadline allows for a base rate below 921600.
        let transfer = frame.transferTime * Double(Wire.baudRate) / Double(min(lineRate, Wire.baudRate))
        // The board's time starts when the bytes leave, not when the frame
        // was asked for: `nextFrame` may have rendered it, and a slow render
        // must not count against the ACK or as the board's decode time.
        let sent = clock()
        inFlight = (nextSeq, sent + timing.ackMargin + transfer, wasFull, sent, frame)
        transport.write(Data(frame.bytes))
    }

    private func log(_ line: String) {
        onLog?(line)
    }
}
