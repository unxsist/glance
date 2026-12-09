#if os(Windows)
import Foundation
import GlanceCore
import WinSDK

/// Vitals of a Windows machine: processor times from the kernel (overall
/// and per core), `GlobalMemoryStatusEx`, the interface table for network
/// rates and `GetSystemPowerStatus` for the battery. Windows has no load
/// average; the sample carries the busy cores averaged over the last minute
/// the way the Unix figure decays, so the vitals page reads the same.
public final class WindowsSystemStats: SystemStatsSource {
    private var rates = CounterRates()
    private var load: Double = 0
    private var loadAt: TimeInterval?
    private let hostname = Win32.hostName() ?? ""
    private let processorTimes = WindowsSystemStats.loadProcessorTimes()

    public init() {}

    public func sample() -> SystemSample {
        var s = SystemSample()
        let now = Uptime.seconds
        let cpu = cpuTicks()
        (s.cpu, s.cores) = rates.cpu(total: cpu.total, cores: cpu.cores)
        var memory = MEMORYSTATUSEX()
        memory.dwLength = DWORD(MemoryLayout<MEMORYSTATUSEX>.size)
        if GlobalMemoryStatusEx(&memory) {
            s.memoryTotal = memory.ullTotalPhys
            s.memoryUsed = memory.ullTotalPhys - min(memory.ullTotalPhys, memory.ullAvailPhys)
        }
        let net = WindowsSystemStats.networkBytes()
        (s.networkDown, s.networkUp) = rates.network(received: net.received, sent: net.sent, at: now)
        s.loadAverage = loadAverage(busyCores: s.cpu * Double(max(1, s.cores.count)), at: now)
        s.uptime = TimeInterval(GetTickCount64()) / 1000
        s.hostname = hostname
        var power = SYSTEM_POWER_STATUS()
        if GetSystemPowerStatus(&power), let battery = WindowsSystemStats.battery(flag: power.BatteryFlag, percent: power.BatteryLifePercent, acLine: power.ACLineStatus) {
            s.battery = battery.level
            s.charging = battery.charging
        }
        return s
    }

    /// One-minute exponential average, like the first Unix load figure.
    func loadAverage(busyCores: Double, at now: TimeInterval) -> Double {
        defer { loadAt = now }
        guard let last = loadAt, now > last else {
            load = busyCores
            return load
        }
        let keep = exp(-(now - last) / 60)
        load = load * keep + busyCores * (1 - keep)
        return load
    }

    /// The battery from `SYSTEM_POWER_STATUS`: nil without one (flag 128)
    /// or when Windows does not know (255). Full on mains counts as
    /// charging, as on Linux.
    public static func battery(flag: UInt8, percent: UInt8, acLine: UInt8) -> (level: Double, charging: Bool)? {
        guard flag & 128 == 0, flag != 255, percent <= 100 else { return nil }
        let charging = flag & 8 != 0 || (acLine == 1 && percent == 100)
        return (Double(percent) / 100, charging)
    }

    // MARK: Processor times

    typealias QuerySystemInformation = @convention(c) (Int32, UnsafeMutableRawPointer?, ULONG, UnsafeMutablePointer<ULONG>?) -> Int32

    /// `NtQuerySystemInformation`, looked up at run time: the per-core
    /// times have no other documented source short of performance counters.
    static func loadProcessorTimes() -> QuerySystemInformation? {
        guard let ntdll = GetModuleHandleW(Array("ntdll.dll".utf16) + [0]),
              let address = GetProcAddress(ntdll, "NtQuerySystemInformation") else { return nil }
        return unsafeBitCast(address, to: QuerySystemInformation.self)
    }

    func cpuTicks() -> (total: CPUTicks?, cores: [CPUTicks]) {
        var cores: [CPUTicks] = []
        if let query = processorTimes {
            // SYSTEM_PROCESSOR_PERFORMANCE_INFORMATION: idle, kernel (which
            // includes idle), user, two reserved 64-bit counts and a 32-bit
            // one; 48 bytes each.
            let stride = 48
            let count = max(1, Int(GetActiveProcessorCount(WORD(ALL_PROCESSOR_GROUPS))))
            var buffer = [UInt8](repeating: 0, count: stride * count)
            var length: ULONG = 0
            let status = buffer.withUnsafeMutableBytes { query(8, $0.baseAddress, ULONG($0.count), &length) }
            if status == 0 {
                buffer.withUnsafeBytes { raw in
                    for i in 0..<(Int(length) / stride) {
                        let base = i * stride
                        let idle = raw.loadUnaligned(fromByteOffset: base, as: UInt64.self)
                        let kernel = raw.loadUnaligned(fromByteOffset: base + 8, as: UInt64.self)
                        let user = raw.loadUnaligned(fromByteOffset: base + 16, as: UInt64.self)
                        cores.append(CPUTicks(busy: kernel &+ user &- idle, idle: idle))
                    }
                }
            }
        }
        var idle = FILETIME(), kernel = FILETIME(), user = FILETIME()
        guard GetSystemTimes(&idle, &kernel, &user) else { return (nil, cores) }
        func ticks(_ t: FILETIME) -> UInt64 { UInt64(t.dwHighDateTime) << 32 | UInt64(t.dwLowDateTime) }
        return (CPUTicks(busy: ticks(kernel) &+ ticks(user) &- ticks(idle), idle: ticks(idle)), cores)
    }

    // MARK: Network

    /// Bytes through the physical interfaces: hardware, not a filter
    /// driver's copy of one (which would count the same traffic twice),
    /// not loopback.
    static func networkBytes() -> (received: UInt64, sent: UInt64) {
        var table: UnsafeMutablePointer<MIB_IF_TABLE2>?
        guard GetIfTable2(&table) == NO_ERROR, let table else { return (0, 0) }
        defer { FreeMibTable(table) }
        var received: UInt64 = 0, sent: UInt64 = 0
        let count = Int(table.pointee.NumEntries)
        withUnsafeMutablePointer(to: &table.pointee.Table) { first in
            first.withMemoryRebound(to: MIB_IF_ROW2.self, capacity: count) { rows in
                for i in 0..<count {
                    let row = rows[i]
                    guard row.InterfaceAndOperStatusFlags.HardwareInterface != 0,
                          row.InterfaceAndOperStatusFlags.FilterInterface == 0,
                          row.Type != IF_TYPE_SOFTWARE_LOOPBACK else { continue }
                    received &+= row.InOctets
                    sent &+= row.OutOctets
                }
            }
        }
        return (received, sent)
    }
}
#endif
