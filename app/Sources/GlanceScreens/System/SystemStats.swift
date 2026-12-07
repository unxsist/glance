import Foundation

/// One reading of the host machine's vitals.
public struct SystemSample: Equatable, Sendable {
    /// Overall CPU use, 0...1.
    public var cpu: Double = 0
    /// Per-core CPU use, 0...1 each.
    public var cores: [Double] = []
    public var memoryUsed: UInt64 = 0
    public var memoryTotal: UInt64 = 0
    /// Bytes per second over all interfaces.
    public var networkDown: Double = 0
    public var networkUp: Double = 0
    /// 0...1, nil on machines without a battery.
    public var battery: Double?
    public var charging: Bool?
    public var loadAverage: Double = 0
    public var uptime: TimeInterval = 0
    public var hostname: String = ""

    public init() {}
}

/// Supplies vitals. `sample()` is called about once a second from the render
/// thread and must return quickly; rates are computed between calls.
public protocol SystemStatsSource: AnyObject {
    func sample() -> SystemSample
}

/// Animated fake vitals for the simulator and screenshots.
public final class SampleSystemStats: SystemStatsSource {
    private var tick = 0

    public init() {}

    public func sample() -> SystemSample {
        tick += 1
        let t = Double(tick)
        var s = SystemSample()
        s.cores = (0..<8).map { 0.35 + 0.3 * sin(t / 3 + Double($0) * 0.9) + 0.15 * sin(t * 1.3 + Double($0)) }.map { max(0.02, min(1, $0)) }
        s.cpu = s.cores.reduce(0, +) / Double(s.cores.count)
        s.memoryTotal = 32 << 30
        s.memoryUsed = UInt64(Double(s.memoryTotal) * (0.58 + 0.04 * sin(t / 9)))
        s.networkDown = 2_400_000 * (0.5 + 0.5 * sin(t / 4))
        s.networkUp = 380_000 * (0.5 + 0.5 * sin(t / 5 + 1))
        s.battery = 0.82
        s.charging = true
        s.loadAverage = 2.4 + sin(t / 6)
        s.uptime = 3 * 86_400 + 4 * 3_600 + t
        s.hostname = "macbook"
        return s
    }
}
