import Foundation

/// Cumulative CPU time counters (in ticks) for one CPU or for all of them.
public struct CPUTicks: Equatable, Sendable {
    public var busy: UInt64
    public var idle: UInt64

    public init(busy: UInt64, idle: UInt64) {
        self.busy = busy
        self.idle = idle
    }

    /// Fraction of time busy between `earlier` and `self`, 0...1.
    public func usage(since earlier: CPUTicks) -> Double {
        let busyDelta = busy &- earlier.busy, idleDelta = idle &- earlier.idle
        // Counters that went backwards (a CPU going offline) wrap to huge values.
        guard busy >= earlier.busy, idle >= earlier.idle else { return 0 }
        let total = busyDelta + idleDelta
        return total == 0 ? 0 : min(1, Double(busyDelta) / Double(total))
    }
}

/// Parsers for the Linux `/proc` and `/sys` files that `LinuxSystemStats`
/// reads. Pure functions over text, so they are tested with fixtures.
public enum ProcParser {
    /// `/proc/stat`: the aggregate `cpu` line first, then `cpu0`, `cpu1`, ...
    /// Idle time counts `idle` and `iowait`; steal and guest are left out of
    /// busy (guest is already inside user).
    public static func cpu(_ text: String) -> (total: CPUTicks?, cores: [CPUTicks]) {
        var total: CPUTicks?
        var cores: [(Int, CPUTicks)] = []
        for line in text.split(separator: "\n") where line.hasPrefix("cpu") {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            guard fields.count >= 5 else { continue }
            let n = fields.dropFirst().prefix(8).map { UInt64($0) ?? 0 }
            func f(_ i: Int) -> UInt64 { i < n.count ? n[i] : 0 }
            // user nice system idle iowait irq softirq steal
            let ticks = CPUTicks(busy: f(0) + f(1) + f(2) + f(5) + f(6), idle: f(3) + f(4))
            let name = fields[0]
            if name == "cpu" {
                total = ticks
            } else if let index = Int(name.dropFirst(3)) {
                cores.append((index, ticks))
            }
        }
        return (total, cores.sorted { $0.0 < $1.0 }.map(\.1))
    }

    /// `/proc/meminfo`: total and used bytes, where used means not available
    /// to new programs (`MemTotal - MemAvailable`).
    public static func memory(_ text: String) -> (used: UInt64, total: UInt64) {
        var values: [String: UInt64] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let number = parts[1].split(separator: " ").first.flatMap { UInt64($0) } ?? 0
            values[String(parts[0])] = number * 1024
        }
        let total = values["MemTotal"] ?? 0
        let available = values["MemAvailable"]
            ?? ((values["MemFree"] ?? 0) + (values["Buffers"] ?? 0) + (values["Cached"] ?? 0))
        return (total >= available ? total - available : 0, total)
    }

    /// Interfaces whose traffic is not the machine's own: loopback, and the
    /// virtual links containers and VMs bridge through (counting them would
    /// count the same bytes twice).
    public static func isVirtualInterface(_ name: String) -> Bool {
        name == "lo" || ["veth", "docker", "br-", "virbr", "vnet", "cni", "flannel", "podman"].contains { name.hasPrefix($0) }
    }

    /// `/proc/net/dev`: received and sent bytes summed over real interfaces.
    public static func network(_ text: String) -> (received: UInt64, sent: UInt64) {
        var rx: UInt64 = 0, tx: UInt64 = 0
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let name = parts[0].trimmingCharacters(in: .whitespaces)
            guard !isVirtualInterface(name) else { continue }
            let fields = parts[1].split(separator: " ", omittingEmptySubsequences: true)
            guard fields.count >= 9 else { continue }
            rx &+= UInt64(fields[0]) ?? 0
            tx &+= UInt64(fields[8]) ?? 0
        }
        return (rx, tx)
    }

    /// `/proc/loadavg`: the one-minute load average.
    public static func load(_ text: String) -> Double {
        text.split(separator: " ").first.flatMap { Double($0) } ?? 0
    }

    /// `/proc/uptime`: seconds since boot.
    public static func uptime(_ text: String) -> TimeInterval {
        text.split(separator: " ").first.flatMap { Double($0) } ?? 0
    }

    /// One `/sys/class/power_supply/<name>/` folder of type `Battery`:
    /// `capacity` (percent) and `status`. Returns nil when unreadable.
    public static func battery(capacity: String?, status: String?) -> (level: Double, charging: Bool)? {
        guard let capacity, let percent = Double(capacity.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        let s = status?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return (max(0, min(1, percent / 100)), s == "charging" || s == "full")
    }
}

/// Turns two readings of cumulative counters into rates. Shared by the Linux
/// and macOS sources.
struct CounterRates {
    private var lastTotal: CPUTicks?
    private var lastCores: [CPUTicks] = []
    private var lastNet: (rx: UInt64, tx: UInt64, at: TimeInterval)?

    mutating func cpu(total: CPUTicks?, cores: [CPUTicks]) -> (Double, [Double]) {
        defer {
            lastTotal = total
            lastCores = cores
        }
        let overall = total.flatMap { t in lastTotal.map { t.usage(since: $0) } } ?? 0
        let perCore = cores.enumerated().map { i, c in i < lastCores.count ? c.usage(since: lastCores[i]) : 0 }
        return (overall, perCore)
    }

    mutating func network(received: UInt64, sent: UInt64, at time: TimeInterval) -> (down: Double, up: Double) {
        defer { lastNet = (received, sent, time) }
        guard let last = lastNet, time > last.at, received >= last.rx, sent >= last.tx else { return (0, 0) }
        let dt = time - last.at
        return (Double(received - last.rx) / dt, Double(sent - last.tx) / dt)
    }
}

/// Vitals of a Linux machine from `/proc` and `/sys`. `root` lets tests
/// point it at a fixture tree.
public final class LinuxSystemStats: SystemStatsSource {
    private let root: URL
    private var rates = CounterRates()
    private let clock: () -> TimeInterval
    private var batteryFolders: [URL]?

    public init(root: URL = URL(fileURLWithPath: "/"), clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.root = root
        self.clock = clock
    }

    private func read(_ path: String) -> String? {
        try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    public func sample() -> SystemSample {
        var s = SystemSample()
        let cpu = ProcParser.cpu(read("proc/stat") ?? "")
        (s.cpu, s.cores) = rates.cpu(total: cpu.total, cores: cpu.cores)
        (s.memoryUsed, s.memoryTotal) = ProcParser.memory(read("proc/meminfo") ?? "")
        let net = ProcParser.network(read("proc/net/dev") ?? "")
        (s.networkDown, s.networkUp) = rates.network(received: net.received, sent: net.sent, at: clock())
        s.loadAverage = ProcParser.load(read("proc/loadavg") ?? "")
        s.uptime = ProcParser.uptime(read("proc/uptime") ?? "")
        s.hostname = (read("proc/sys/kernel/hostname") ?? read("etc/hostname") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let battery = readBattery() {
            s.battery = battery.level
            s.charging = battery.charging
        }
        return s
    }

    private func readBattery() -> (level: Double, charging: Bool)? {
        if batteryFolders == nil {
            let base = root.appendingPathComponent("sys/class/power_supply")
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []
            batteryFolders = entries.sorted().map { base.appendingPathComponent($0) }.filter { folder in
                (try? String(contentsOf: folder.appendingPathComponent("type"), encoding: .utf8))?
                    .trimmingCharacters(in: .whitespacesAndNewlines) == "Battery"
            }
        }
        for folder in batteryFolders ?? [] {
            let capacity = try? String(contentsOf: folder.appendingPathComponent("capacity"), encoding: .utf8)
            let status = try? String(contentsOf: folder.appendingPathComponent("status"), encoding: .utf8)
            if let b = ProcParser.battery(capacity: capacity, status: status) { return b }
        }
        return nil
    }
}

/// The vitals source for the machine this runs on: Mach and IOKit on macOS,
/// `/proc` on Linux, the Win32 counters on Windows, animated sample data
/// anywhere else.
public func makePlatformSystemStats() -> SystemStatsSource {
    #if os(macOS)
    return MacSystemStats()
    #elseif os(Linux)
    return LinuxSystemStats()
    #elseif os(Windows)
    return WindowsSystemStats()
    #else
    return SampleSystemStats()
    #endif
}
