import Foundation

/// Fixed-size rolling histogram over time, for sparklines. Amounts are added
/// into the bucket their time falls in; reading at a later time shifts in
/// empty buckets, so an idle series decays to zero without any writes.
public struct RateSeries: Equatable, Sendable {
    /// Seconds per bucket.
    public let bucket: TimeInterval
    /// Number of buckets kept; the window is `bucket * capacity` seconds.
    public let capacity: Int
    private var values: [Double]
    /// Index (time / bucket) of the newest bucket in `values`.
    private var newest: Int64?

    public init(bucket: TimeInterval, capacity: Int) {
        precondition(bucket > 0 && capacity > 0)
        self.bucket = bucket
        self.capacity = capacity
        self.values = Array(repeating: 0, count: capacity)
    }

    /// Two minutes in 2 s buckets: per-session token throughput.
    public static func tokenRate() -> RateSeries { RateSeries(bucket: 2, capacity: 60) }
    /// One hour in 1 min buckets: spending across all sessions.
    public static func costBurn() -> RateSeries { RateSeries(bucket: 60, capacity: 60) }

    public var window: TimeInterval { bucket * Double(capacity) }

    private func index(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 / bucket).rounded(.down)) }

    public mutating func add(_ amount: Double, at date: Date) {
        guard amount.isFinite, amount != 0 else { return }
        let i = index(date)
        guard let newest else {
            self.newest = i
            values[capacity - 1] = amount
            return
        }
        if i > newest {
            shift(by: i - newest)
            self.newest = i
            values[capacity - 1] += amount
        } else {
            let age = Int(newest - i)
            guard age < capacity else { return }  // older than the window
            values[capacity - 1 - age] += amount
        }
    }

    private mutating func shift(by steps: Int64) {
        if steps >= Int64(capacity) {
            values = Array(repeating: 0, count: capacity)
        } else if steps > 0 {
            let n = Int(steps)
            values.removeFirst(n)
            values.append(contentsOf: repeatElement(0, count: n))
        }
    }

    /// Bucket totals, oldest first, with the last bucket containing `now`.
    public func totals(at now: Date) -> [Double] {
        guard let newest else { return Array(repeating: 0, count: capacity) }
        var copy = self
        let i = index(now)
        if i > newest { copy.shift(by: i - newest) }
        return copy.values
    }

    /// Bucket totals divided by the bucket length: amount per second.
    public func perSecond(at now: Date) -> [Double] { totals(at: now).map { $0 / bucket } }

    /// Bucket totals scaled to amount per hour (cost burn).
    public func perHour(at now: Date) -> [Double] { totals(at: now).map { $0 * 3600 / bucket } }

    /// Sum over the whole window ending at `now`.
    public func sum(at now: Date) -> Double { totals(at: now).reduce(0, +) }

    /// Average rate per second over roughly the last `seconds`, counting
    /// only the elapsed part of the current bucket.
    public func recentRate(at now: Date, over seconds: TimeInterval) -> Double {
        let n = max(1, min(capacity, Int((seconds / bucket).rounded(.up))))
        let intoBucket = now.timeIntervalSince1970.truncatingRemainder(dividingBy: bucket)
        let elapsed = Double(n - 1) * bucket + max(intoBucket, bucket * 0.25)
        return totals(at: now).suffix(n).reduce(0, +) / elapsed
    }

    public var isEmpty: Bool { newest == nil }
}
