import Foundation

#if canImport(IOKit)
import IOKit
#endif

/// What changed between two scans of the serial ports.
public struct PortChanges: Equatable, Sendable {
    public var added: [SerialDevice]
    public var removed: [SerialDevice]
    public var isEmpty: Bool { added.isEmpty && removed.isEmpty }

    /// Compares two scans by device path; a port whose USB details changed
    /// under the same path (another board in the same socket between scans)
    /// counts as removed and added.
    public static func between(_ old: [SerialDevice], _ new: [SerialDevice]) -> PortChanges {
        let oldByPath = Dictionary(old.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let newByPath = Dictionary(new.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let added = new.filter { oldByPath[$0.path] != $0 }
        let removed = old.filter { newByPath[$0.path] != $0 }
        return PortChanges(added: added, removed: removed)
    }
}

/// Watches for serial ports appearing and disappearing.
///
/// Rescans once per `interval` everywhere. On macOS it also listens for
/// IOKit publish/terminate notifications on serial services and rescans at
/// once, so a plugged-in board shows up without waiting for the next tick.
/// Callbacks run on `queue`.
public final class PortWatcher {
    /// Called with every non-empty change, starting with the initial scan
    /// (everything present counts as added).
    public var onChange: ((PortChanges, [SerialDevice]) -> Void)?

    public let queue: DispatchQueue
    public let interval: TimeInterval
    private let lister: () -> [SerialDevice]
    private var timer: DispatchSourceTimer?
    private var current: [SerialDevice] = []
    #if canImport(IOKit)
    private var notifyPort: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    #endif

    /// - Parameter lister: what to scan with; tests pass a fake.
    public init(interval: TimeInterval = 1.0, queue: DispatchQueue = DispatchQueue(label: "glance.serial.watcher"),
                lister: @escaping () -> [SerialDevice] = SerialDiscovery.list) {
        self.interval = interval
        self.queue = queue
        self.lister = lister
    }

    deinit {
        timer?.cancel()
        #if canImport(IOKit)
        stopIOKit()
        #endif
    }

    /// The ports seen by the latest scan.
    public var devices: [SerialDevice] { queue.sync { current } }

    public func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(100))
            t.setEventHandler { [weak self] in self?.rescan() }
            timer = t
            t.resume()
            #if canImport(IOKit)
            startIOKit()
            #endif
        }
    }

    public func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
            #if canImport(IOKit)
            stopIOKit()
            #endif
        }
    }

    /// Scans now (on `queue`) instead of waiting for the next tick.
    public func rescanSoon() {
        queue.async { [weak self] in self?.rescan() }
    }

    private func rescan() {
        let fresh = SerialDevice.sortedForDisplay(lister())
        let changes = PortChanges.between(current, fresh)
        current = fresh
        if !changes.isEmpty { onChange?(changes, fresh) }
    }

    #if canImport(IOKit)
    private func startIOKit() {
        guard notifyPort == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        IONotificationPortSetDispatchQueue(port, queue)
        notifyPort = port
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceMatchingCallback = { refcon, iterator in
            // Drain the iterator: IOKit only re-arms once it is empty.
            while case let entry = IOIteratorNext(iterator), entry != 0 { IOObjectRelease(entry) }
            guard let refcon else { return }
            let watcher = Unmanaged<PortWatcher>.fromOpaque(refcon).takeUnretainedValue()
            // The /dev node can lag the notification slightly.
            watcher.queue.asyncAfter(deadline: .now() + 0.2) { [weak watcher] in watcher?.rescan() }
        }
        for type in [kIOPublishNotification, kIOTerminatedNotification] {
            guard let matching = IOServiceMatching(SerialDiscovery.serialServiceClass) else { continue }
            var iterator: io_iterator_t = 0
            if IOServiceAddMatchingNotification(port, type, matching, callback, context, &iterator) == KERN_SUCCESS {
                while case let entry = IOIteratorNext(iterator), entry != 0 { IOObjectRelease(entry) }
                iterators.append(iterator)
            }
        }
    }

    private func stopIOKit() {
        iterators.forEach { IOObjectRelease($0) }
        iterators.removeAll()
        if let port = notifyPort { IONotificationPortDestroy(port) }
        notifyPort = nil
    }
    #endif
}
