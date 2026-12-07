import Foundation

/// A two-way byte pipe to one board: a USB serial port, or an in-memory link
/// to a virtual board. Implementations deliver callbacks on a queue of their
/// own; callers must not assume the main thread.
public protocol ByteTransport: AnyObject {
    /// Queues bytes for sending. Never blocks.
    func write(_ data: Data)
    /// Called with each chunk of received bytes, in order.
    var onReceive: ((Data) -> Void)? { get set }
    /// Called once when the link ends; the error is nil for a clean close.
    var onClose: ((Error?) -> Void)? { get set }
    func close()
}
