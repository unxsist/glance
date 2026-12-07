#if os(macOS)
import Darwin
import Foundation
import IOKit.ps

/// Vitals of this Mac from Mach (CPU, memory), sysctl (interfaces, boot
/// time, RAM size) and IOKit power sources (battery). Every call is cheap;
/// the battery is re-read at most every 20 seconds.
public final class MacSystemStats: SystemStatsSource {
    private var rates = CounterRates()
    private var battery: (level: Double, charging: Bool)?
    private var batteryReadAt: TimeInterval = -.infinity
    private let hostname: String = MacSystemStats.readHostname()
    private let memoryTotal: UInt64 = MacSystemStats.sysctlUInt64("hw.memsize") ?? 0

    public init() {}

    public func sample() -> SystemSample {
        var s = SystemSample()
        let now = ProcessInfo.processInfo.systemUptime
        let cpu = MacSystemStats.cpuTicks()
        (s.cpu, s.cores) = rates.cpu(total: cpu.total, cores: cpu.cores)
        s.memoryTotal = memoryTotal
        s.memoryUsed = min(memoryTotal, MacSystemStats.memoryUsed())
        let net = MacSystemStats.networkBytes()
        (s.networkDown, s.networkUp) = rates.network(received: net.received, sent: net.sent, at: now)
        var loads = [Double](repeating: 0, count: 3)
        if getloadavg(&loads, 3) > 0 { s.loadAverage = loads[0] }
        s.uptime = MacSystemStats.uptime()
        s.hostname = hostname
        if now - batteryReadAt > 20 {
            battery = MacSystemStats.readBattery()
            batteryReadAt = now
        }
        s.battery = battery?.level
        s.charging = battery?.charging
        return s
    }

    static func cpuTicks() -> (total: CPUTicks?, cores: [CPUTicks]) {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return (nil, []) }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }
        var cores: [CPUTicks] = []
        var busy: UInt64 = 0, idle: UInt64 = 0
        for i in 0..<Int(count) {
            let base = i * Int(CPU_STATE_MAX)
            func tick(_ state: Int32) -> UInt64 { UInt64(UInt32(bitPattern: info[base + Int(state)])) }
            let core = CPUTicks(busy: tick(CPU_STATE_USER) + tick(CPU_STATE_SYSTEM) + tick(CPU_STATE_NICE), idle: tick(CPU_STATE_IDLE))
            cores.append(core)
            busy += core.busy
            idle += core.idle
        }
        return (CPUTicks(busy: busy, idle: idle), cores)
    }

    /// What Activity Monitor calls "memory used": app memory, wired and compressed.
    static func memoryUsed() -> UInt64 {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let appPages = UInt64(stats.internal_page_count), purgeable = UInt64(stats.purgeable_count)
        let pages = (appPages > purgeable ? appPages - purgeable : 0) + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)
        return pages * UInt64(pageSize)
    }

    /// Bytes in and out over the physical interfaces (`en*`), from the 64-bit
    /// counters in the routing table's interface list.
    static func networkBytes() -> (received: UInt64, sent: UInt64) {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0, length > 0 else { return (0, 0) }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0 else { return (0, 0) }
        var rx: UInt64 = 0, tx: UInt64 = 0
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                guard header.ifm_msglen > 0 else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= length {
                    let info = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE) + 1)
                    if if_indextoname(UInt32(info.ifm_index), &name) != nil, String(cString: name).hasPrefix("en") {
                        rx &+= info.ifm_data.ifi_ibytes
                        tx &+= info.ifm_data.ifi_obytes
                    }
                }
                offset += Int(header.ifm_msglen)
            }
        }
        return (rx, tx)
    }

    static func uptime() -> TimeInterval {
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0 else { return 0 }
        let booted = Double(boot.tv_sec) + Double(boot.tv_usec) / 1_000_000
        return max(0, Date().timeIntervalSince1970 - booted)
    }

    static func sysctlUInt64(_ name: String) -> UInt64? {
        var value: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        return sysctlbyname(name, &value, &size, nil, 0) == 0 ? value : nil
    }

    static func readHostname() -> String {
        var name = [CChar](repeating: 0, count: 256)
        guard gethostname(&name, name.count) == 0 else { return "mac" }
        let full = String(cString: name)
        return full.hasSuffix(".local") ? String(full.dropLast(6)) : full
    }

    static func readBattery() -> (level: Double, charging: Bool)? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }
            let charging = (description[kIOPSIsChargingKey] as? Bool ?? false)
                || (description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
            return (max(0, min(1, Double(current) / Double(maximum))), charging)
        }
        return nil
    }
}
#endif
