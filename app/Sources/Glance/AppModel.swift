#if canImport(AppKit) && canImport(SwiftUI)
import GlanceCockpit
import GlanceCore
import SwiftUI

/// Polls ports and OpenCode on an interval and publishes the latest snapshot.
/// Polling is the walking-skeleton approach; the event stream replaces it.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var snapshot = Snapshot()
    @Published private(set) var lastUpdated: Date?

    private var poller: Task<Void, Never>?

    init() {
        poller = Task { [weak self] in
            while !Task.isCancelled {
                let snapshot = await Snapshot.capture()
                guard let self else { return }
                self.snapshot = snapshot
                self.lastUpdated = Date()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    deinit {
        poller?.cancel()
    }
}
#endif
