import Foundation
import GlanceCore

/// A real `BoardSession` and a `VirtualBoard` on a modelled clock, with the
/// things between two frames that take time on a real desk: bytes on the
/// serial line, the USB bridge, the board decoding and pushing pixels to
/// its panel, the ACK coming back, the session's timer and the host's
/// render timer. Nothing sleeps; `run(until:)` plays events in order.
///
/// It answers "what does the panel show, and when" for tools and tests
/// (`glance-proto timeline`), where `LinkSimulator` answers "how many bytes".
/// The board's costs are measured (docs/protocol.md, section 10); what is
/// assumed is marked so below.
public final class LinkTimeline {
    /// What a board spends on a packet, in seconds.
    public struct BoardCosts: Sendable {
        /// Firmware before 0.5 ran a DEFLATE565 stream through its decoder
        /// once without output before drawing it.
        public var checkFixed = 0.0
        public var checkPerPixel = 0.0
        public var inflateFixed = 0.000_06
        public var inflatePerPixel = 0.175e-6
        /// SPI at 40 MHz.
        public var panelPerPixel = 0.415e-6
        /// Assumed, not measured: run-length and raw pixels are copied, not
        /// decoded.
        public var copyPerPixel = 0.05e-6
        /// Assumed, not measured.
        public var jpegPerPixel = 1.0e-6
        /// Assumed, not measured: unframing and the CRC of any packet.
        public var perPacket = 0.000_03

        public init() {}

        /// Firmware 0.5: one pass, fixed Huffman tables kept between
        /// streams. The per-pixel figures are the measured ones; the fixed
        /// cost is an estimate until a 0.5 board has been measured.
        public static let firmware05 = BoardCosts()
        /// Firmware 0.4 as measured on an ESP32-D0WD-V3 with an ST7789.
        public static var firmware04: BoardCosts {
            var c = BoardCosts()
            c.checkFixed = 0.000_349
            c.checkPerPixel = 0.109e-6
            c.inflateFixed = 0.000_400
            return c
        }

        func cost(of packet: Packet) -> (decode: Double, panel: Double) {
            guard case .draw(let d) = packet else { return (perPacket, 0) }
            let px = Double(d.w * d.h)
            switch d.encoding {
            case .deflate565:
                return (perPacket + checkFixed + inflateFixed + (checkPerPixel + inflatePerPixel) * px, panelPerPixel * px)
            case .jpeg:
                return (perPacket + jpegPerPixel * px, panelPerPixel * px)
            default:
                return (perPacket + copyPerPixel * px, panelPerPixel * px)
            }
        }
    }

    /// How the host makes frames.
    public struct Host: Sendable {
        /// The render timer (the engine's is 50 Hz).
        public var renderInterval = 1.0 / 50
        /// Render when the session asks for a frame, not only on the timer.
        public var justInTime = true
        /// Hand a frame the timer rendered to the session at once, instead
        /// of at the session's next tick.
        public var pumpsAfterRender = true
        public init() {}

        /// The host up to Glance 0.4: frames come from the render timer
        /// and wait for the session's tick.
        public static var timerOnly: Host {
            var h = Host()
            h.justInTime = false
            h.pumpsAfterRender = false
            return h
        }
    }

    /// One frame's way to the panel.
    public struct Frame: Sendable {
        public var seq: UInt16
        /// The session wrote it.
        public var sentAt: Double
        public var bytes: Int
        public var draws = 0
        public var pixels = 0
        /// Its last byte reached the board.
        public var arrivedAt = 0.0
        /// Seconds the board spent decoding and on its panel.
        public var decode = 0.0
        public var panel = 0.0
        /// The board had drawn all of it (and sent the ACK).
        public var shownAt = 0.0
        /// The ACK reached the session; 0 while it has not.
        public var ackAt = 0.0
        /// What the panel showed then.
        public var picture: [UInt16] = []
        public var scroll = 0
    }

    public let board: VirtualBoard
    public private(set) var session: BoardSession!
    public var costs: BoardCosts
    public var host: Host
    /// Seconds a byte spends in the USB bridge and the host's driver, each
    /// way, on top of its time on the line. Assumed: a CH340 hands bytes
    /// over once per 1 ms USB frame.
    public var bridgeLatency = 0.001
    /// Seconds per byte when set (a Wi-Fi link's throughput); nil uses the
    /// session's serial rate, ten bits a byte.
    public var secondsPerByte: Double?
    /// Asked for a frame at a time: a new one when the picture changed,
    /// else nil (as a deck does).
    public var render: ((Double) -> Bitmap?)?
    public var now: Double { time.now }
    /// Every frame the board acknowledged or was still drawing, in order.
    public private(set) var frames: [Frame] = []

    /// The modelled clock, shared with the board and the session.
    private final class Time { var now = 0.0 }
    private let time = Time()
    private var events: [(time: Double, order: Int, action: () -> Void)] = []
    private var order = 0
    private var line: Line!
    private var unsent: Bitmap?
    private var lineFreeAt = 0.0
    private var boardFreeAt = 0.0
    private var open: Frame?
    private var framer = PacketFramer()

    /// A link that has finished its handshake (and its change to a faster
    /// line, when `fasterRates` has one) by the time this returns.
    public init(costs: BoardCosts = .firmware05, host: Host = Host(), firmware: (UInt8, UInt8, UInt8) = VirtualBoard.firmwareVersion,
                fasterRates: [Int] = [2_000_000], configure: ((BoardSession, VirtualBoard) -> Void)? = nil) {
        self.costs = costs
        self.host = host
        let time = self.time
        board = VirtualBoard(uid: [2, 0, 0, 0, 0, 1], clock: { time.now })
        board.reportedFirmware = firmware
        if firmware.0 == 0, firmware.1 < 5 { board.supportsScroll = false }
        line = Line(self)
        board.onSendAtBaud = { [weak self] data, baud in self?.fromBoard(data, baud) }
        session = BoardSession(transport: line, clock: { time.now })
        session.fasterRates = fasterRates
        session.nextFrame = { [weak self] time in
            guard let self else { return nil }
            if self.host.justInTime, let frame = self.render?(time) { self.unsent = frame }
            defer { self.unsent = nil }
            return self.unsent
        }
        configure?(session, board)
        board.boot()
        session.start()
        every(session.timing.tickInterval) { [weak self] in self?.session.tick() }
        every(0.1) { [weak self] in self?.board.tick() }
        every(host.renderInterval) { [weak self] in
            guard let self, let frame = self.render?(self.now) else { return }
            self.unsent = frame
            if self.host.pumpsAfterRender { self.session.pump() }
        }
        run(until: 3)
    }

    /// Runs `action` at `time` (now, if that has passed).
    public func at(_ time: Double, _ action: @escaping () -> Void) {
        order += 1
        events.append((max(time, now), order, action))
    }

    private func every(_ interval: Double, _ action: @escaping () -> Void) {
        at(now + interval) { [weak self] in
            action()
            self?.every(interval, action)
        }
    }

    /// Plays everything due up to `time`.
    public func run(until time: Double) {
        while let i = events.indices.min(by: { (events[$0].time, events[$0].order) < (events[$1].time, events[$1].order) }),
              events[i].time <= time {
            let event = events.remove(at: i)
            self.time.now = event.time
            event.action()
        }
        self.time.now = max(now, time)
    }

    private func byteTime(_ baud: Int) -> Double { secondsPerByte ?? 10 / Double(baud) }

    /// The session wrote `data`: each packet reaches the board when its
    /// last byte has crossed the line, and takes effect when the board has
    /// dealt with the ones before it and with this one.
    private func fromHost(_ data: Data) {
        let baud = line.baudRate
        let start = max(now, lineFreeAt)
        lineFreeAt = start + Double(data.count) * byteTime(baud)
        var sent = 0
        var chunk: [UInt8] = []
        for byte in data {
            chunk.append(byte)
            sent += 1
            guard byte == 0 else { continue }
            let bytes = chunk
            chunk = []
            let arrival = start + Double(sent) * byteTime(baud) + bridgeLatency
            var packet: Packet?
            for case .packet(let p) in framer.push(bytes) { packet = p }
            let cost: (decode: Double, panel: Double) = packet.map { costs.cost(of: $0) } ?? (costs.perPacket, 0)
            boardFreeAt = max(boardFreeAt, arrival) + cost.decode + cost.panel
            track(packet, bytes: bytes.count, arrival: arrival, cost: cost, done: boardFreeAt)
            let seq: UInt16? = { if case .frameEnd(let s)? = packet { return s } else { return nil } }()
            at(boardFreeAt) { [weak self] in
                guard let self else { return }
                self.board.receive(Data(bytes), atBaud: baud)
                if let seq, let i = self.frames.lastIndex(where: { $0.seq == seq && $0.picture.isEmpty }) {
                    self.frames[i].picture = self.board.displayed
                    self.frames[i].scroll = self.board.scrollOffset
                }
            }
        }
    }

    private func track(_ packet: Packet?, bytes: Int, arrival: Double, cost: (decode: Double, panel: Double), done: Double) {
        switch packet {
        case .draw(let d)?:
            var f = open ?? Frame(seq: 0, sentAt: now, bytes: 0)
            f.draws += 1
            f.pixels += d.w * d.h
            f.bytes += bytes
            f.decode += cost.decode
            f.panel += cost.panel
            open = f
        case .scroll?:
            var f = open ?? Frame(seq: 0, sentAt: now, bytes: 0)
            f.bytes += bytes
            f.decode += cost.decode
            open = f
        case .frameEnd(let seq)?:
            var f = open ?? Frame(seq: 0, sentAt: now, bytes: 0)
            open = nil
            f.seq = seq
            f.bytes += bytes
            f.decode += cost.decode
            f.arrivedAt = arrival
            f.shownAt = done
            frames.append(f)
        default:
            break
        }
    }

    private func fromBoard(_ data: Data, _ baud: Int) {
        at(now + Double(data.count) * byteTime(baud) + bridgeLatency) { [weak self] in
            guard let self else { return }
            let good = baud == self.line.baudRate
            var acks = PacketFramer()
            if good {
                for case .packet(.ack(let seq, _)) in acks.push(data) {
                    if let i = self.frames.lastIndex(where: { $0.seq == seq && $0.ackAt == 0 }) { self.frames[i].ackAt = self.now }
                }
            }
            self.line.onReceive?(good ? data : VirtualBoardTransport.garble(data))
        }
    }

    private final class Line: BaudSwitchable {
        var onReceive: ((Data) -> Void)?
        var onClose: ((Error?) -> Void)?
        private weak var timeline: LinkTimeline?
        private(set) var baudRate = Wire.baudRate

        init(_ timeline: LinkTimeline) { self.timeline = timeline }
        func setBaudRate(_ rate: Int) throws { baudRate = rate }
        func write(_ data: Data) { timeline?.fromHost(data) }
        func close() {}
    }
}
