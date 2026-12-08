import Foundation
import GlanceScreens

/// Every configured printer and its connection: what the printer page
/// reads. Give it the `printers` list of the configuration; it starts,
/// keeps and drops connections as the list changes.
public final class PrinterHub: PrinterSource, @unchecked Sendable {
    private let lock = NSLock()
    private var links: [BambuLink] = []
    private var unsupported: [PrinterSettings] = []
    private var order: [String] = []
    private let options: BambuLink.Options
    public var log: (@Sendable (String) -> Void)?

    public init(options: BambuLink.Options = BambuLink.Options()) {
        self.options = options
    }

    /// Takes a new list. Printers whose settings did not change keep their
    /// connection; the others are dropped and connected afresh.
    public func configure(_ printers: [PrinterSettings]) {
        lock.lock()
        var kept: [BambuLink] = []
        var dropped = links
        var others: [PrinterSettings] = []
        for settings in printers {
            guard settings.kind == "bambu" else {
                others.append(settings)
                continue
            }
            if let at = dropped.firstIndex(where: { $0.settings == settings }) {
                kept.append(dropped.remove(at: at))
            } else {
                let link = BambuLink(settings: settings, options: options, log: log)
                kept.append(link)
                link.start()
            }
        }
        links = kept
        unsupported = others
        order = printers.map(\.id)
        lock.unlock()
        for link in dropped { link.stop() }
    }

    public func stop() { configure([]) }

    public var settings: [PrinterSettings] {
        lock.lock()
        defer { lock.unlock() }
        return links.map(\.settings) + unsupported
    }

    public func printers() -> [PrinterStatus] {
        lock.lock()
        let links = self.links, others = unsupported, order = self.order
        lock.unlock()
        var list = links.map(\.status)
        for other in others {
            var s = PrinterStatus(id: other.id, name: other.name)
            s.link = .offline(.other("Glance does not know the printer kind \"\(other.kind)\""))
            list.append(s)
        }
        return list.sorted { (order.firstIndex(of: $0.id) ?? 0) < (order.firstIndex(of: $1.id) ?? 0) }
    }

    /// The connection to the printer with this id (diagnostics).
    public func link(_ id: String) -> BambuLink? {
        lock.lock()
        defer { lock.unlock() }
        return links.first { $0.settings.id == id }
    }
}
