import Foundation

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// A printer saying "here I am" on the local network.
///
/// Bambu Lab printers send a datagram every few seconds, to UDP ports 2021
/// and 1990, shaped like an SSDP notification:
///
///     NOTIFY * HTTP/1.1
///     NT: urn:bambulab-com:device:3dprinter:1
///     USN: <serial>
///     Location: <address>
///     DevModel.bambu.com: C12
///     DevName.bambu.com: <name>
///
/// Glance only listens for these, for a few seconds at setup. It never
/// scans the network or asks anything.
public struct BambuAnnouncement: Equatable, Sendable {
    public var serial: String
    public var host: String
    /// The maker's code for the model, e.g. `C12`.
    public var modelCode: String?
    /// The name the owner gave the printer.
    public var name: String?

    static let notificationType = "urn:bambulab-com:device:3dprinter:1"

    /// Model codes seen in announcements, in words. Codes not listed are
    /// shown as they are.
    static let models: [String: String] = [
        "3DPrinter-X1-Carbon": "X1 Carbon", "3DPrinter-X1": "X1",
        "C11": "P1P", "C12": "P1S", "C13": "X1E", "N1": "A1 mini", "N2S": "A1",
    ]

    /// The model in words, when the code is a known one.
    public var model: String? {
        modelCode.map { BambuAnnouncement.models[$0] ?? $0 }
    }

    /// A short name for the page: the owner's name for it, else the model.
    public var suggestedName: String {
        if let name, !name.isEmpty { return name }
        return model ?? "Printer"
    }

    /// Reads one datagram. Anything that is not a Bambu printer's
    /// announcement (other devices use the same ports' neighbours) is nil.
    public static func parse(_ datagram: [UInt8]) -> BambuAnnouncement? {
        let text = String(decoding: datagram, as: UTF8.self)
        var lines = text.split(whereSeparator: { $0 == "\r\n" || $0 == "\n" || $0 == "\r" }).map(String.init)
        guard let first = lines.first, first.uppercased().hasPrefix("NOTIFY ") || first.uppercased().hasPrefix("HTTP/") else { return nil }
        lines.removeFirst()
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard (headers["nt"] ?? headers["st"])?.lowercased() == notificationType else { return nil }
        guard let serial = headers["usn"], !serial.isEmpty, let host = headers["location"], !host.isEmpty else { return nil }
        // An address only: a URL or anything with a path is some other device.
        guard host.allSatisfy({ $0.isASCII && ($0.isNumber || $0.isLetter || $0 == "." || $0 == ":" || $0 == "-") }),
              serial.allSatisfy({ $0.isASCII && ($0.isNumber || $0.isLetter) }) else { return nil }
        return BambuAnnouncement(serial: serial, host: host, modelCode: headers["devmodel.bambu.com"], name: headers["devname.bambu.com"])
    }
}

/// Listens for announcements. Passive: it binds the two ports and waits.
public enum BambuDiscovery {
    public static let ports: [UInt16] = [2021, 1990]
}

#if !os(Windows)
extension BambuDiscovery {
    /// Every printer heard within `seconds`, one entry per serial number.
    /// Ports that cannot be bound (another program holds one without
    /// sharing) are skipped; `problems` says which.
    public static func listen(seconds: Double, ports: [UInt16] = BambuDiscovery.ports, problems: inout [String]) -> [BambuAnnouncement] {
        var sockets: [Int32] = []
        for port in ports {
            if let fd = bind(port: port) { sockets.append(fd) } else { problems.append("could not listen on UDP port \(port)") }
        }
        defer { for fd in sockets { close(fd) } }
        guard !sockets.isEmpty else { return [] }
        var found: [BambuAnnouncement] = []
        let deadline = Date().addingTimeInterval(seconds)
        var buffer = [UInt8](repeating: 0, count: 2048)
        while true {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { break }
            var polls = sockets.map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
            guard poll(&polls, nfds_t(polls.count), Int32(left * 1000) + 1) > 0 else { continue }
            for p in polls where p.revents & Int16(POLLIN) != 0 {
                let n = recv(p.fd, &buffer, buffer.count, 0)
                guard n > 0, let a = BambuAnnouncement.parse(Array(buffer[0..<n])) else { continue }
                if !found.contains(where: { $0.serial == a.serial }) { found.append(a) }
            }
        }
        return found
    }

    /// A UDP socket on `port` of every interface, shared with other
    /// listeners (a slicer listens on the same port).
    private static func bind(port: UInt16) -> Int32? {
        #if canImport(Glibc)
        let fd = socket(AF_INET, Int32(SOCK_DGRAM.rawValue), 0)
        #else
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        #endif
        guard fd >= 0 else { return nil }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &one, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: 0)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Foundation.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else {
            close(fd)
            return nil
        }
        // The announcements are also sent to the SSDP group on some
        // firmware; joining it is harmless where they are broadcast.
        var group = ip_mreq(imr_multiaddr: in_addr(s_addr: inet_addr("239.255.255.250")), imr_interface: in_addr(s_addr: 0))
        setsockopt(fd, Int32(IPPROTO_IP), IP_ADD_MEMBERSHIP, &group, socklen_t(MemoryLayout<ip_mreq>.size))
        return fd
    }
}
#endif
