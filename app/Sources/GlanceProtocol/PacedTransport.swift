import Foundation
import GlanceCore

/// Puts a serial line's speed on a transport that has none: bytes written
/// reach the far end only after the time they would take on the wire
/// (10 bits a byte), one write after another. A virtual board behind it
/// acknowledges frames at a real board's pace, so link budgets, frame rates
/// and the step-keeping of a wall can be measured without hardware.
/// Bytes from the board pass straight through (they are a few bytes an ACK).
public final class PacedTransport: BaudSwitchable, @unchecked Sendable {
    public let inner: ByteTransport
    /// Bits per second on the modelled line. Changing the line rate through
    /// `setBaudRate` scales it.
    public private(set) var bitsPerSecond: Double
    private let queue = DispatchQueue(label: "glance.paced")
    private let lock = NSLock()
    private var busyUntil = DispatchTime.now()

    public var onReceive: ((Data) -> Void)? {
        get { inner.onReceive }
        set { inner.onReceive = newValue }
    }

    public var onClose: ((Error?) -> Void)? {
        get { inner.onClose }
        set { inner.onClose = newValue }
    }

    public init(_ inner: ByteTransport, bitsPerSecond: Double) {
        self.inner = inner
        self.bitsPerSecond = max(1200, bitsPerSecond)
    }

    public func write(_ data: Data) {
        let seconds = Double(data.count * 10) / bitsPerSecond
        let due: DispatchTime = lock.withLock {
            let start = max(busyUntil, DispatchTime.now())
            busyUntil = start + seconds
            return busyUntil
        }
        queue.asyncAfter(deadline: due) { [inner] in inner.write(data) }
    }

    public func close() { inner.close() }

    public var baudRate: Int { (inner as? BaudSwitchable)?.baudRate ?? Int(bitsPerSecond) }

    public func setBaudRate(_ rate: Int) throws {
        guard let switchable = inner as? BaudSwitchable else { return }
        let old = switchable.baudRate
        try switchable.setBaudRate(rate)
        if old > 0 { lock.withLock { bitsPerSecond *= Double(rate) / Double(old) } }
    }
}
