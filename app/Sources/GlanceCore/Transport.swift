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

/// A transport whose line speed can change while open: a serial port, or
/// the link to a virtual board. `BoardSession` uses it to move a board to a
/// faster rate after the handshake (docs/protocol.md, section 9).
public protocol BaudSwitchable: ByteTransport {
    /// The rate the host end runs at.
    var baudRate: Int { get }
    /// Changes the host end's rate. Call while nothing is being sent.
    func setBaudRate(_ rate: Int) throws
}
