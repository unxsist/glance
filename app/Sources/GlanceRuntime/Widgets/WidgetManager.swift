import Foundation

/// Watches the widget folder: every script in it (not in subfolders) becomes
/// a `WidgetHost`, started when it appears, restarted when it changes and
/// stopped when it goes. Polls once a second, which works everywhere and
/// catches editors that replace files instead of writing them.
public final class WidgetManager: @unchecked Sendable {
    public private(set) var folder: URL
    /// Called (on the widget queue) when widgets appear or disappear.
    public var onListChanged: (() -> Void)?
    /// Called (on the widget queue) when a widget has a new frame or state.
    public var onWidgetUpdate: ((WidgetHost) -> Void)?
    public var log: ((String) -> Void)?

    public let queue = DispatchQueue(label: "glance.widgets")
    private let finder: InterpreterFinder
    private let limits: WidgetLimits
    /// Extra environment for widget processes (screen size, theme). Read at every launch.
    public var environment: () -> [String: String]
    /// Preferred JavaScript runtime, read at every launch.
    public var runtime: () -> String?
    private let pollInterval: Double

    private let lock = NSLock()
    private var _hosts: [String: WidgetHost] = [:]
    private var signatures: [String: Signature] = [:]
    private var supportSignature: [String: Signature] = [:]
    private var timer: DispatchSourceTimer?

    struct Signature: Equatable {
        var modified: Date?
        var size: Int
        var executable: Bool
    }

    public init(folder: URL, finder: InterpreterFinder = InterpreterFinder(), limits: WidgetLimits = WidgetLimits(),
                pollInterval: Double = 1, environment: @escaping () -> [String: String] = { [:] },
                runtime: @escaping () -> String? = { nil }) {
        self.folder = folder
        self.finder = finder
        self.limits = limits
        self.pollInterval = pollInterval
        self.environment = environment
        self.runtime = runtime
    }

    /// Widgets by page id, sorted by name.
    public var hosts: [WidgetHost] {
        lock.lock()
        defer { lock.unlock() }
        return _hosts.values.sorted { $0.name < $1.name }
    }

    public func host(pageID: String) -> WidgetHost? {
        lock.lock()
        defer { lock.unlock() }
        return _hosts.values.first { $0.pageID == pageID }
    }

    public func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            scan()
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + pollInterval, repeating: pollInterval, leeway: .milliseconds(100))
            t.setEventHandler { [weak self] in self?.scan() }
            t.resume()
            timer = t
        }
    }

    public func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
        }
        for host in hosts { host.stop() }
        lock.lock()
        _hosts.removeAll()
        lock.unlock()
        queue.sync { signatures.removeAll(); supportSignature.removeAll() }
    }

    /// Points the manager at another folder: stops every widget and loads the new ones.
    public func setFolder(_ url: URL) {
        let running = queue.sync { timer != nil }
        stop()
        queue.sync { folder = url }
        if running { start() }
        onListChanged?()
    }

    /// Restarts every widget (e.g. after the theme changed, since they get it
    /// in their environment).
    public func restartAll() {
        for host in hosts { host.reload() }
    }

    /// Scans now instead of waiting for the next tick. Tests use it.
    public func scanNow() { queue.sync { scan() } }

    private func scan() {
        let fm = FileManager.default
        let entries = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey], options: [])) ?? []
        var widgets: [String: (URL, Signature)] = [:]
        var support: [String: Signature] = [:]
        for url in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            let executable = fm.isExecutableFile(atPath: url.path)
            let sig = Signature(modified: values?.contentModificationDate, size: values?.fileSize ?? 0, executable: executable)
            if WidgetFiles.isWidget(url, isExecutable: executable) {
                var name = WidgetFiles.name(of: url)
                if widgets[name] != nil { name = url.lastPathComponent }
                widgets[name] = (url, sig)
            } else {
                support[url.lastPathComponent] = sig
            }
        }

        var listChanged = false
        lock.lock()
        let current = _hosts
        lock.unlock()
        for (name, host) in current where widgets[name] == nil || widgets[name]!.0 != host.url {
            log?("widget \(name) removed")
            host.stop()
            lock.lock(); _hosts[name] = nil; lock.unlock()
            signatures[name] = nil
            listChanged = true
        }
        let supportChanged = !supportSignature.isEmpty && supportSignature != support
        supportSignature = support
        for (name, (url, sig)) in widgets.sorted(by: { $0.key < $1.key }) {
            lock.lock()
            let existing = _hosts[name]
            lock.unlock()
            if let existing {
                if signatures[name] != sig || supportChanged {
                    log?("widget \(name) changed; reloading")
                    signatures[name] = sig
                    existing.reload()
                }
                continue
            }
            let host = WidgetHost(url: url, name: name, queue: DispatchQueue(label: "glance.widget.\(name)"), finder: finder,
                                  limits: limits, environment: { [weak self] in self?.environment() ?? [:] },
                                  runtime: { [weak self] in self?.runtime() })
            host.log = { [weak self] in self?.log?($0) }
            host.onUpdate = { [weak self, weak host] in
                guard let self, let host else { return }
                self.onWidgetUpdate?(host)
            }
            lock.lock(); _hosts[name] = host; lock.unlock()
            signatures[name] = sig
            log?("widget \(name) loaded from \(url.path)")
            host.start()
            listChanged = true
        }
        if listChanged { onListChanged?() }
    }
}
