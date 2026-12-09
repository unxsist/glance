import Foundation

// The protocol messages that set up and report the wireless link
// (docs/wireless.md, "Messages"; docs/protocol.md lists the types). They
// travel as ordinary packets; this file builds and parses them, so the
// `Packet` enum itself stays as it is (they arrive as `.unknown`).

extension MessageType {
    /// Host to device, over USB only: network, password, pairing key, hints.
    public static let netJoin: UInt8 = 0x0D
    /// Host to device: forget the network and the pairing key; Wi-Fi off.
    public static let netForget: UInt8 = 0x0E
    /// Host to device: asks for NET_STATUS.
    public static let netQuery: UInt8 = 0x0F
    /// Device to host: where the wireless link stands. Never the password.
    public static let netStatus: UInt8 = 0x88
}

extension BoardInfo.Flags {
    /// The firmware has Wi-Fi (0.3+).
    public static let wireless = BoardInfo.Flags(rawValue: 1 << 5)
    /// A network and a pairing key are stored.
    public static let wirelessConfigured = BoardInfo.Flags(rawValue: 1 << 6)
}

extension Packet {
    public static func netJoin(_ join: WirelessJoin) throws -> Packet {
        .unknown(type: MessageType.netJoin, payload: try join.payload())
    }

    public static let netForget = Packet.unknown(type: MessageType.netForget, payload: [])
    public static let netQuery = Packet.unknown(type: MessageType.netQuery, payload: [])

    /// The status, if this is a NET_STATUS packet.
    public var netStatus: WirelessStatus? {
        guard case .unknown(let type, let payload) = self, type == MessageType.netStatus else { return nil }
        return WirelessStatus(payload: payload)
    }
}

/// A board's wireless state, as NET_STATUS reports it.
public struct WirelessStatus: Equatable, Sendable {
    /// Mirrors `gn_net_state_t` in the firmware.
    public enum State: UInt8, Sendable, CaseIterable {
        case off = 0, joining, noNetwork, seeking, connecting, handshake, online, rejected, standby

        /// Short uppercase label for UIs.
        public var label: String {
            switch self {
            case .off: return "OFF"
            case .joining: return "JOINING"
            case .noNetwork: return "NO NETWORK"
            case .seeking: return "LOOKING FOR HOST"
            case .connecting: return "CONNECTING"
            case .handshake: return "CHECKING PAIRING"
            case .online: return "ONLINE"
            case .rejected: return "HOST REJECTED BOARD"
            case .standby: return "STANDBY (USB)"
            }
        }
    }

    public var state: State = .off
    public var configured = false
    /// dBm; 0 when not joined.
    public var rssi: Int = 0
    /// The board's address, "" when it has none.
    public var address = ""
    /// The host it is connected to (or dialling), "" when none.
    public var hostAddress = ""
    public var hostPort: UInt16 = 0
    /// Fingerprint of the stored pairing key (`WirelessWire.keyID`), empty when none.
    public var keyID: [UInt8] = []
    /// Raw `gn_error_t` of the last failure.
    public var lastError: UInt8 = 0
    public var connects = 0
    public var drops = 0
    public var ssid = ""

    public init() {}

    public var lastErrorText: String? {
        switch lastError {
        case 0: return nil
        case 1: return "not a Glance host"
        case 2: return "the host does not know this board; pair it again"
        case 3: return "the host refused the connection"
        case 4: return "pairing key check failed"
        case 5: return "a record failed its check"
        case 6: return "the board's cryptography failed"
        case 7: return "the board and Glance speak different Wi-Fi link versions; update the board's firmware over USB, or Glance if the board is newer"
        default: return "error \(lastError)"
        }
    }

    /// `state.label`, except that a board turned away for its link
    /// version says what to do about it.
    public var stateLabel: String {
        state == .rejected && lastError == 7 ? "UPDATE NEEDED" : state.label
    }

    // state:u8 configured:u8 rssi:i8 ip:4 host_ip:4 host_port:u16 key_id:4
    // last_error:u8 connects:u16 drops:u16 ssid_len:u8 ssid
    public var payload: [UInt8] {
        var w = ByteWriter()
        w.u8(state.rawValue)
        w.u8(configured ? 1 : 0)
        w.u8(UInt8(bitPattern: Int8(clamping: rssi)))
        w.bytes += WirelessJoin.ipv4(address) ?? [0, 0, 0, 0]
        w.bytes += WirelessJoin.ipv4(hostAddress) ?? [0, 0, 0, 0]
        w.u16(hostPort)
        w.bytes += keyID.count == 4 ? keyID : [0, 0, 0, 0]
        w.u8(lastError)
        w.u16(UInt16(clamping: connects))
        w.u16(UInt16(clamping: drops))
        let s = Array(ssid.utf8.prefix(32))
        w.u8(UInt8(s.count))
        w.bytes += s
        return w.bytes
    }

    public init?(payload: [UInt8]) {
        var r = ByteReader(payload)
        guard let st = r.u8(), let configured = r.u8(), let rssi = r.u8(), let ip = r.take(4), let hip = r.take(4),
              let hport = r.u16(), let kid = r.take(4), let err = r.u8(), let connects = r.u16(), let drops = r.u16(),
              let n = r.u8(), let ssid = r.take(Int(n)) else { return nil }
        state = State(rawValue: st) ?? .off
        self.configured = configured != 0
        self.rssi = Int(Int8(bitPattern: rssi))
        func dotted(_ b: [UInt8]) -> String { b == [0, 0, 0, 0] ? "" : b.map(String.init).joined(separator: ".") }
        address = dotted(ip)
        hostAddress = dotted(hip)
        hostPort = hport
        keyID = kid == [0, 0, 0, 0] ? [] : kid
        lastError = err
        self.connects = Int(connects)
        self.drops = Int(drops)
        self.ssid = String(decoding: ssid, as: UTF8.self)
    }

    public var packet: Packet { .unknown(type: MessageType.netStatus, payload: payload) }
}
