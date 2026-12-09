import Foundation
import GlanceCore
import GlanceProtocol
import GlanceRuntime
#if os(Windows)
import WinSDK
#endif

/// A board on Wi-Fi without the hardware: the firmware model behind the
/// real wireless code (`WirelessBoard`: UDP discovery, the TCP handshake,
/// encrypted records), already paired with an engine by writing the same
/// key into the engine's key store and the stand-in's flash. The demo uses
/// it for its Wi-Fi board, the self-test to prove the listener works.
final class WirelessStandIn {
    let wireless: WirelessBoard
    let id: String

    /// - Parameters:
    ///   - dir: holds the stand-in's "flash"; the engine's key file is next to its config.
    ///   - keysFile: the engine's `wireless-keys.json`.
    ///   - port: the engine's wireless port.
    ///   - targets: where its discovery queries go (`127.0.0.1` reaches a host on
    ///     this machine without relying on broadcasts).
    init(uid: [UInt8], ssid: String, dir: URL, keysFile: URL, port: UInt16, targets: [String], log: ((String) -> Void)? = nil) throws {
        id = uid.map { String(format: "%02x", $0) }.joined()
        let key = GlanceCrypto.secureRandomBytes(32)
        let hex = key.map { String(format: "%02x", $0) }.joined()
        // The engine side: what pairing over USB would have stored.
        var boards: [String: Any] = [:]
        if let data = try? Data(contentsOf: keysFile), let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let b = o["boards"] as? [String: Any] { boards = b }
        boards[id] = ["key": hex, "paired": Date().timeIntervalSince1970.rounded(), "ssid": ssid]
        try FileManager.default.createDirectory(at: keysFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["version": 1, "boards": boards], options: [.prettyPrinted, .sortedKeys]).write(to: keysFile)
        chmod(keysFile.path, 0o600)
        // The board side: the same key in its flash. The password is a placeholder;
        // nothing joins a real network.
        let state = dir.appendingPathComponent("board-\(id).json")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stored = WirelessBoard.Stored(ssid: ssid, password: "stand-in", key: key, port: port, hints: targets)
        try JSONEncoder().encode(stored).write(to: state)
        var o = WirelessBoard.Options()
        o.statePath = state
        o.address = "127.0.0.1"
        o.discoveryTargets = targets
        o.joinDelay = 0.2
        o.queryFast = 0.5
        wireless = WirelessBoard(board: VirtualBoard(uid: uid), options: o)
        wireless.onLog = log
    }

    func start() { wireless.start() }
    func stop() { wireless.stop() }
}

extension WirelessStandIn {
    /// A TCP port nothing listens on right now (the kernel's pick).
    static func freePort() -> UInt16? {
        #if os(Windows)
        WinSock.start()
        let s = socket(AF_INET, Int32(SOCK_STREAM), 0)
        guard s != INVALID_SOCKET else { return nil }
        defer { closesocket(s) }
        var addr = sockaddr_in()
        addr.sin_family = ADDRESS_FAMILY(AF_INET)
        addr.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        var len = Int32(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, len) == 0 && getsockname(s, $0, &len) == 0 }
        }
        return ok ? UInt16(bigEndian: addr.sin_port) : nil
        #else
        #if os(Linux)
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0 else { return nil }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard withUnsafeMutablePointer(to: &addr, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }) == 0 else { return nil }
        return UInt16(bigEndian: addr.sin_port)
        #endif
    }
}
