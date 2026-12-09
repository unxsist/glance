import Foundation
import GlanceCore

/// Message type bytes. 0x01-0x7F travel host to device, 0x80-0xFF back.
public enum MessageType {
    public static let hello: UInt8 = 0x01
    public static let draw: UInt8 = 0x02
    public static let frameEnd: UInt8 = 0x03
    public static let backlight: UInt8 = 0x04
    public static let led: UInt8 = 0x05
    public static let time: UInt8 = 0x06
    public static let rotate: UInt8 = 0x07
    public static let touchCalibration: UInt8 = 0x08
    public static let config: UInt8 = 0x09
    public static let reboot: UInt8 = 0x0A
    public static let bye: UInt8 = 0x0B
    public static let speed: UInt8 = 0x0C
    public static let scroll: UInt8 = 0x10

    public static let info: UInt8 = 0x81
    public static let ack: UInt8 = 0x82
    public static let touch: UInt8 = 0x83
    public static let button: UInt8 = 0x84
    public static let light: UInt8 = 0x85
    public static let log: UInt8 = 0x86
    public static let speedReply: UInt8 = 0x87
}

/// Pixel encoding of a DRAW packet.
public struct PixelEncoding: RawRepresentable, Hashable, Sendable, CustomStringConvertible {
    public var rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let raw565 = PixelEncoding(rawValue: 0)
    public static let rle565 = PixelEncoding(rawValue: 1)
    /// Lossy, for photographs and video (firmware 0.2+).
    public static let jpeg = PixelEncoding(rawValue: 2)
    /// A raw DEFLATE stream of the RAW565 bytes (firmware 0.4+).
    public static let deflate565 = PixelEncoding(rawValue: 3)

    public var description: String {
        switch self {
        case .raw565: return "RAW565"
        case .rle565: return "RLE565"
        case .jpeg: return "JPEG"
        case .deflate565: return "DEFLATE565"
        default: return "encoding \(rawValue)"
        }
    }
}

/// One rectangle of pixels. `data` holds exactly `w * h` pixels in `encoding`.
public struct DrawCommand: Equatable, Sendable {
    public var x: Int, y: Int, w: Int, h: Int
    public var encoding: PixelEncoding
    public var data: [UInt8]

    public init(x: Int, y: Int, w: Int, h: Int, encoding: PixelEncoding, data: [UInt8]) {
        self.x = x; self.y = y; self.w = w; self.h = h
        self.encoding = encoding
        self.data = data
    }

    public var rect: Rect { Rect(x, y, w, h) }
}

/// Panel controller reported by a board.
public enum PanelKind: UInt8, Sendable {
    case unknown = 0, ili9341 = 1, st7789 = 2, virtual = 255
}

/// Touch controller reported by a board.
public enum TouchKind: UInt8, Sendable {
    case none = 0, xpt2046 = 1, cst820 = 2, virtual = 255
}

/// The board a firmware image is built for: INFO's `board` byte
/// (docs/protocol.md, section 3). Images for the ESP32-2432S024 leave the
/// byte off, and every firmware before the ESP32-2432S028 was supported is
/// such an image, so an INFO without it reads as `.esp32_2432S024`.
public enum BoardModel: UInt8, Sendable, CaseIterable, Identifiable {
    /// The 2.4" board, ESP32-2432S024 (R, C and N variants).
    case esp32_2432S024 = 0
    /// The 2.8" board, ESP32-2432S028 ("Cheap Yellow Display").
    case esp32_2432S028 = 1

    public var id: UInt8 { rawValue }

    /// The vendor's name: "ESP32-2432S024".
    public var model: String {
        switch self {
        case .esp32_2432S024: return "ESP32-2432S024"
        case .esp32_2432S028: return "ESP32-2432S028"
        }
    }

    /// The screen's diagonal: `2.4"`.
    public var screenSize: String {
        switch self {
        case .esp32_2432S024: return "2.4\""
        case .esp32_2432S028: return "2.8\""
        }
    }

    /// `ESP32-2432S028 (2.8")`, for logs and lists.
    public var displayName: String { "\(model) (\(screenSize))" }

    /// `2432s028`: the firmware's build environment, image and folder names
    /// (`esp32-2432s028`, `glance-esp32-2432s028.bin`, `docs/flash/2432s028/`)
    /// and what `--board` takes.
    public var slug: String {
        switch self {
        case .esp32_2432S024: return "2432s024"
        case .esp32_2432S028: return "2432s028"
        }
    }

    /// Reads what a person types for a board: the slug, the model name in
    /// any case, with or without `esp32-`, or the screen size (`2.8`, `2.8"`,
    /// `28`).
    public init?(name: String) {
        var n = name.trimmingCharacters(in: .whitespaces).lowercased()
        if n.hasPrefix("esp32-") { n.removeFirst(6) }
        if n.hasSuffix("r") && n.count == 9 { n.removeLast() }  // 2432s028r: the resistive variant's full name
        if n.hasSuffix("\"") { n.removeLast() }
        switch n {
        case "2432s024", "s024", "024", "2.4", "24": self = .esp32_2432S024
        case "2432s028", "s028", "028", "2.8", "28", "cyd": self = .esp32_2432S028
        default: return nil
        }
    }
}

/// What a board says about itself in INFO.
public struct BoardInfo: Equatable, Sendable {
    public struct Flags: OptionSet, Hashable, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        /// The screen does not show host content: repaint fully.
        public static let idle = Flags(rawValue: 1 << 0)
        /// First INFO since the board reset.
        public static let boot = Flags(rawValue: 1 << 1)
        public static let timeSynced = Flags(rawValue: 1 << 2)
        public static let touchCalibrated = Flags(rawValue: 1 << 3)
        public static let flipped = Flags(rawValue: 1 << 4)
    }

    /// What a board does beyond the first version of the protocol (INFO's
    /// `features` byte, zero before firmware 0.5).
    public struct Features: OptionSet, Hashable, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        /// Takes SCROLL: the panel shows its frame memory shifted sideways,
        /// which is how a page slide is done (docs/protocol.md, section 5.1).
        public static let scroll = Features(rawValue: 1 << 0)
    }

    public var protocolVersion: UInt8 = Wire.protocolVersion
    public var firmwareVersion: (UInt8, UInt8, UInt8) = (0, 0, 0)
    public var width = Wire.width
    public var height = Wire.height
    /// Raw byte; see `panelKind`.
    public var panel: UInt8 = 0
    /// Raw byte; see `touchKind`.
    public var touch: UInt8 = 0
    /// Factory MAC address, stable per board.
    public var uid: [UInt8] = [0, 0, 0, 0, 0, 0]
    public var maxPayload = Wire.maxPayload
    public var flags: Flags = []
    /// Bit per supported `PixelEncoding` raw value.
    public var encodings: UInt8 = 0b011
    public var panelID: UInt32 = 0
    public var resetReason: UInt8 = 0
    public var features: Features = []
    public var uptimeMs: UInt32 = 0
    public var freeHeap: UInt32 = 0
    /// Fastest line rate the board may be switched to with SPEED; 0 when it
    /// cannot switch (firmware before 0.2, whose INFO ends before this field).
    public var maxBaud: UInt32 = 0
    /// Raw byte; see `boardModel`. 0 (ESP32-2432S024) when INFO ends before it.
    public var board: UInt8 = 0

    public init() {}

    /// The board the firmware is built for; nil for a board id this host
    /// does not know (newer firmware).
    public var boardModel: BoardModel? { BoardModel(rawValue: board) }
    public var panelKind: PanelKind? { PanelKind(rawValue: panel) }
    public var touchKind: TouchKind? { TouchKind(rawValue: touch) }
    public var firmwareString: String { "\(firmwareVersion.0).\(firmwareVersion.1).\(firmwareVersion.2)" }
    /// The uid as `aa:bb:cc:dd:ee:ff`; use it to recognise a board across ports.
    public var uidString: String { uid.map { String(format: "%02x", $0) }.joined(separator: ":") }

    public func supports(_ encoding: PixelEncoding) -> Bool {
        encoding.rawValue < 8 && encodings & (1 << encoding.rawValue) != 0
    }

    public static func == (a: BoardInfo, b: BoardInfo) -> Bool {
        a.payload == b.payload
    }

    var payload: [UInt8] {
        var w = ByteWriter()
        w.u8(protocolVersion)
        w.u8(firmwareVersion.0); w.u8(firmwareVersion.1); w.u8(firmwareVersion.2)
        w.u16(UInt16(width)); w.u16(UInt16(height))
        w.u8(panel); w.u8(touch)
        w.bytes += uid.count == 6 ? uid : Array((uid + [0, 0, 0, 0, 0, 0]).prefix(6))
        w.u16(UInt16(maxPayload))
        w.u8(flags.rawValue); w.u8(encodings)
        w.u32(panelID)
        w.u8(resetReason); w.u8(features.rawValue)
        w.u32(uptimeMs); w.u32(freeHeap)
        // Trailing fields are left off while they are zero, as the firmware
        // does: maxBaud from 0.2, the board byte on images for other boards
        // than the ESP32-2432S024 (which needs maxBaud in front of it).
        if maxBaud != 0 || board != 0 { w.u32(maxBaud) }
        if board != 0 { w.u8(board) }
        return w.bytes
    }

    init?(payload: [UInt8]) {
        var r = ByteReader(payload)
        guard let version = r.u8(), let major = r.u8(), let minor = r.u8(), let patch = r.u8(),
              let width = r.u16(), let height = r.u16(), let panel = r.u8(), let touch = r.u8(),
              let uid = r.take(6), let maxPayload = r.u16(), let flags = r.u8(), let encodings = r.u8(),
              let panelID = r.u32(), let reset = r.u8(), let features = r.u8(), let uptime = r.u32(), let heap = r.u32()
        else { return nil }
        protocolVersion = version
        firmwareVersion = (major, minor, patch)
        self.width = Int(width); self.height = Int(height)
        self.panel = panel; self.touch = touch
        self.uid = uid
        self.maxPayload = Int(maxPayload)
        self.flags = Flags(rawValue: flags)
        self.encodings = encodings
        self.panelID = panelID
        resetReason = reset
        self.features = Features(rawValue: features)
        uptimeMs = uptime
        freeHeap = heap
        maxBaud = r.u32() ?? 0
        board = r.u8() ?? 0
    }
}

/// Resistive touch calibration: raw readings to unflipped logical pixels in
/// 16.16 fixed point. `x = (ax*rawX + bx*rawY + cx) >> 16`, same for y.
public struct TouchCalibration: Equatable, Sendable {
    public var ax: Int32, bx: Int32, cx: Int32
    public var ay: Int32, by: Int32, cy: Int32

    public init(ax: Int32, bx: Int32, cx: Int32, ay: Int32, by: Int32, cy: Int32) {
        self.ax = ax; self.bx = bx; self.cx = cx
        self.ay = ay; self.by = by; self.cy = cy
    }

    /// All zero: tells the board to go back to its built-in default.
    public static let reset = TouchCalibration(ax: 0, bx: 0, cx: 0, ay: 0, by: 0, cy: 0)

    public func apply(rawX: Int, rawY: Int) -> Point {
        let x = (Int64(ax) * Int64(rawX) + Int64(bx) * Int64(rawY) + Int64(cx)) >> 16
        let y = (Int64(ay) * Int64(rawX) + Int64(by) * Int64(rawY) + Int64(cy)) >> 16
        return Point(Int(x), Int(y))
    }

    /// Least-squares fit from three or more (raw, screen) pairs, e.g. taps on
    /// targets shown by the host. Returns nil if the points are degenerate.
    public static func fit(raw: [Point], screen: [Point]) -> TouchCalibration? {
        guard raw.count == screen.count, raw.count >= 3 else { return nil }
        // Normal equations for [rx ry 1] * [a b c]^T = target.
        var m = [[Double]](repeating: [0, 0, 0], count: 3)
        var vx = [0.0, 0.0, 0.0], vy = [0.0, 0.0, 0.0]
        for (r, s) in zip(raw, screen) {
            let row = [Double(r.x), Double(r.y), 1]
            for i in 0..<3 {
                for j in 0..<3 { m[i][j] += row[i] * row[j] }
                vx[i] += row[i] * Double(s.x)
                vy[i] += row[i] * Double(s.y)
            }
        }
        guard let sx = solve3(m, vx), let sy = solve3(m, vy) else { return nil }
        func fixed(_ v: Double) -> Int32 { Int32(clamping: Int64((v * 65536).rounded())) }
        // +0.5 pixel in cx/cy so the >> 16 truncation rounds to nearest.
        return TouchCalibration(ax: fixed(sx[0]), bx: fixed(sx[1]), cx: fixed(sx[2] + 0.5),
                                ay: fixed(sy[0]), by: fixed(sy[1]), cy: fixed(sy[2] + 0.5))
    }

    private static func solve3(_ a: [[Double]], _ b: [Double]) -> [Double]? {
        func det(_ m: [[Double]]) -> Double {
            m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1])
                - m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0])
                + m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0])
        }
        let d = det(a)
        guard abs(d) > 1e-9 else { return nil }
        return (0..<3).map { col in
            var m = a
            for row in 0..<3 { m[row][col] = b[row] }
            return det(m) / d
        }
    }
}

/// Keys for `Packet.config`. See docs/protocol.md section 7.
public enum ConfigKey: UInt8, Sendable, CaseIterable {
    case panelDriver = 1, touch = 2, panelInvert = 3, panelColorOrder = 4, ledPins = 5, spiMHz = 6, idleTimeout = 7
    /// Firmware 0.5: hardware scrolling the other way round (bit 0 in the
    /// normal rotation, bit 1 when flipped).
    case scrollReverse = 8
}

/// One message of the Glance wire protocol, either direction.
public enum Packet: Equatable, Sendable {
    // Host to device.
    case hello(version: UInt8)
    case draw(DrawCommand)
    case frameEnd(seq: UInt16)
    case backlight(UInt8)
    case led(r: UInt8, g: UInt8, b: UInt8)
    /// UTC seconds and the local offset in minutes east of UTC.
    case time(unix: UInt32, tzMinutes: Int16)
    case rotate(flipped: Bool)
    case touchCalibration(TouchCalibration)
    case config(key: UInt8, value: Int32)
    case reboot
    case bye
    /// Asks the board to switch the line to `baud` (docs/protocol.md section 9).
    case speed(baud: UInt32)
    /// Firmware 0.5: display column x shows frame memory column
    /// `(x + offset) mod 320`; 0 is the normal picture (docs/protocol.md,
    /// section 5.1).
    case scroll(offset: Int)
    // Device to host.
    case info(BoardInfo)
    case ack(seq: UInt16, errors: UInt16)
    case touch(phase: TouchEvent.Phase, x: Int, y: Int, rawX: Int, rawY: Int)
    case button(id: UInt8, event: ButtonEvent)
    case light(UInt16)
    case log(level: UInt8, text: String)
    /// The answer to SPEED, sent at the old rate: status 0 means the board
    /// switches now, 1 that it does not offer that rate.
    case speedReply(baud: UInt32, status: UInt8)
    /// A type this version does not know. Receivers ignore it.
    case unknown(type: UInt8, payload: [UInt8])

    public enum ButtonEvent: UInt8, Sendable {
        case down = 0, up = 1, shortPress = 2, longPress = 3
    }

    public var type: UInt8 {
        switch self {
        case .hello: return MessageType.hello
        case .draw: return MessageType.draw
        case .frameEnd: return MessageType.frameEnd
        case .backlight: return MessageType.backlight
        case .led: return MessageType.led
        case .time: return MessageType.time
        case .rotate: return MessageType.rotate
        case .touchCalibration: return MessageType.touchCalibration
        case .config: return MessageType.config
        case .reboot: return MessageType.reboot
        case .bye: return MessageType.bye
        case .speed: return MessageType.speed
        case .scroll: return MessageType.scroll
        case .speedReply: return MessageType.speedReply
        case .info: return MessageType.info
        case .ack: return MessageType.ack
        case .touch: return MessageType.touch
        case .button: return MessageType.button
        case .light: return MessageType.light
        case .log: return MessageType.log
        case .unknown(let type, _): return type
        }
    }

    public var payload: [UInt8] {
        var w = ByteWriter()
        switch self {
        case .hello(let version): w.u8(version); w.u8(0)
        case .draw(let d):
            w.u16(UInt16(d.x)); w.u16(UInt16(d.y)); w.u16(UInt16(d.w)); w.u16(UInt16(d.h))
            w.u8(d.encoding.rawValue)
            w.bytes += d.data
        case .frameEnd(let seq): w.u16(seq)
        case .backlight(let level): w.u8(level)
        case .led(let r, let g, let b): w.u8(r); w.u8(g); w.u8(b)
        case .time(let unix, let tz): w.u32(unix); w.i16(tz)
        case .rotate(let flipped): w.u8(flipped ? 1 : 0)
        case .touchCalibration(let c):
            for v in [c.ax, c.bx, c.cx, c.ay, c.by, c.cy] { w.i32(v) }
        case .config(let key, let value): w.u8(key); w.i32(value)
        case .reboot, .bye: break
        case .speed(let baud): w.u32(baud)
        case .scroll(let offset): w.u16(UInt16(clamping: max(0, offset)))
        case .speedReply(let baud, let status): w.u32(baud); w.u8(status)
        case .info(let info): w.bytes = info.payload
        case .ack(let seq, let errors): w.u16(seq); w.u16(errors)
        case .touch(let phase, let x, let y, let rawX, let rawY):
            w.u8(phase.rawValue)
            for v in [x, y, rawX, rawY] { w.u16(UInt16(clamping: max(0, v))) }
        case .button(let id, let event): w.u8(id); w.u8(event.rawValue)
        case .light(let level): w.u16(level)
        case .log(let level, let text): w.u8(level); w.bytes += Array(text.utf8)
        case .unknown(_, let payload): w.bytes = payload
        }
        return w.bytes
    }

    /// The packet as it travels: COBS(type, payload, CRC) and a 0x00.
    public func encoded() -> [UInt8] {
        var out = [UInt8]()
        encode(into: &out)
        return out
    }

    /// Appends the framed packet to `out`.
    public func encode(into out: inout [UInt8]) {
        var raw = [type]
        raw += payload
        precondition(raw.count - 1 <= Wire.maxPayload, "payload over \(Wire.maxPayload) bytes")
        let crc = CRC16.checksum(raw)
        raw.append(UInt8(crc >> 8))
        raw.append(UInt8(crc & 0xFF))
        COBS.encode(raw, into: &out)
        out.append(0)
    }

    /// Parses a payload. Returns nil when a known type is too short (an
    /// error); unknown types come back as `.unknown`. Extra trailing bytes are
    /// ignored so later versions can append fields.
    public static func decode(type: UInt8, payload: [UInt8]) -> Packet? {
        var r = ByteReader(payload)
        switch type {
        case MessageType.hello:
            guard let v = r.u8() else { return nil }
            return .hello(version: v)
        case MessageType.draw:
            guard let x = r.u16(), let y = r.u16(), let w = r.u16(), let h = r.u16(), let e = r.u8() else { return nil }
            return .draw(DrawCommand(x: Int(x), y: Int(y), w: Int(w), h: Int(h), encoding: PixelEncoding(rawValue: e), data: r.remaining))
        case MessageType.frameEnd:
            guard let seq = r.u16() else { return nil }
            return .frameEnd(seq: seq)
        case MessageType.backlight:
            guard let level = r.u8() else { return nil }
            return .backlight(level)
        case MessageType.led:
            guard let red = r.u8(), let g = r.u8(), let b = r.u8() else { return nil }
            return .led(r: red, g: g, b: b)
        case MessageType.time:
            guard let unix = r.u32(), let tz = r.i16() else { return nil }
            return .time(unix: unix, tzMinutes: tz)
        case MessageType.rotate:
            guard let f = r.u8() else { return nil }
            return .rotate(flipped: f != 0)
        case MessageType.touchCalibration:
            guard let ax = r.i32(), let bx = r.i32(), let cx = r.i32(), let ay = r.i32(), let by = r.i32(), let cy = r.i32() else { return nil }
            return .touchCalibration(TouchCalibration(ax: ax, bx: bx, cx: cx, ay: ay, by: by, cy: cy))
        case MessageType.config:
            guard let key = r.u8(), let value = r.i32() else { return nil }
            return .config(key: key, value: value)
        case MessageType.reboot: return .reboot
        case MessageType.bye: return .bye
        case MessageType.speed:
            guard let baud = r.u32() else { return nil }
            return .speed(baud: baud)
        case MessageType.scroll:
            // An offset off the screen is the board's to refuse.
            guard let offset = r.u16() else { return nil }
            return .scroll(offset: Int(offset))
        case MessageType.speedReply:
            guard let baud = r.u32(), let status = r.u8() else { return nil }
            return .speedReply(baud: baud, status: status)
        case MessageType.info:
            return BoardInfo(payload: payload).map { .info($0) }
        case MessageType.ack:
            guard let seq = r.u16(), let errors = r.u16() else { return nil }
            return .ack(seq: seq, errors: errors)
        case MessageType.touch:
            guard let p = r.u8(), let phase = TouchEvent.Phase(rawValue: p),
                  let x = r.u16(), let y = r.u16(), let rx = r.u16(), let ry = r.u16() else { return nil }
            return .touch(phase: phase, x: Int(x), y: Int(y), rawX: Int(rx), rawY: Int(ry))
        case MessageType.button:
            guard let id = r.u8(), let e = r.u8(), let event = ButtonEvent(rawValue: e) else { return nil }
            return .button(id: id, event: event)
        case MessageType.light:
            guard let level = r.u16() else { return nil }
            return .light(level)
        case MessageType.log:
            guard let level = r.u8() else { return nil }
            return .log(level: level, text: String(decoding: r.remaining, as: UTF8.self))
        default:
            return .unknown(type: type, payload: payload)
        }
    }
}
