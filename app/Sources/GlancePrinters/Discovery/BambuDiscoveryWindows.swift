#if os(Windows)
import Foundation
import GlanceCore
import WinSDK

extension BambuDiscovery {
    /// Every printer heard within `seconds`, one entry per serial number.
    /// Ports that cannot be bound (a slicer holds one exclusively) are
    /// skipped; `problems` says which.
    public static func listen(seconds: Double, ports: [UInt16] = BambuDiscovery.ports, problems: inout [String]) -> [BambuAnnouncement] {
        WinSock.start()
        var sockets: [SOCKET] = []
        for port in ports {
            if let s = bind(port: port) { sockets.append(s) } else { problems.append("could not listen on UDP port \(port)") }
        }
        defer { for s in sockets { closesocket(s) } }
        guard !sockets.isEmpty else { return [] }
        var found: [BambuAnnouncement] = []
        let deadline = Date().addingTimeInterval(seconds)
        var buffer = [CChar](repeating: 0, count: 2048)
        while true {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { break }
            var polls = sockets.map { WSAPOLLFD(fd: $0, events: Int16(POLLRDNORM), revents: 0) }
            guard WSAPoll(&polls, ULONG(polls.count), Int32(left * 1000) + 1) > 0 else { continue }
            for p in polls where p.revents & Int16(POLLRDNORM) != 0 {
                let n = Int(recv(p.fd, &buffer, Int32(buffer.count), 0))
                guard n > 0, let a = BambuAnnouncement.parse(buffer[0..<n].map { UInt8(bitPattern: $0) }) else { continue }
                if !found.contains(where: { $0.serial == a.serial }) { found.append(a) }
            }
        }
        return found
    }

    /// A UDP socket on `port` of every interface, shared with other
    /// listeners where they allow it (`SO_REUSEADDR` on Windows shares a
    /// UDP port the way `SO_REUSEPORT` does elsewhere).
    private static func bind(port: UInt16) -> SOCKET? {
        let s = socket(AF_INET, Int32(SOCK_DGRAM), Int32(IPPROTO_UDP.rawValue))
        guard s != INVALID_SOCKET else { return nil }
        var one: Int32 = 1
        func set(_ level: Int32, _ name: Int32) {
            _ = withUnsafePointer(to: &one) {
                $0.withMemoryRebound(to: CChar.self, capacity: 4) { setsockopt(s, level, name, $0, 4) }
            }
        }
        set(SOL_SOCKET, SO_REUSEADDR)
        set(SOL_SOCKET, SO_BROADCAST)
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_port = port.bigEndian
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { WinSDK.bind(s, $0, Int32(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else {
            closesocket(s)
            return nil
        }
        // The announcements also go to the SSDP group on some firmware.
        var group = ip_mreq()
        group.imr_multiaddr.S_un.S_addr = UInt32(0xEFFF_FFFA).bigEndian  // 239.255.255.250
        _ = withUnsafePointer(to: &group) {
            $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<ip_mreq>.size) {
                setsockopt(s, Int32(IPPROTO_IP), IP_ADD_MEMBERSHIP, $0, Int32(MemoryLayout<ip_mreq>.size))
            }
        }
        return s
    }
}
#endif
