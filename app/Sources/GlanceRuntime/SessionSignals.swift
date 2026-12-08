import Foundation
import GlanceCockpit

/// What changed for the person at the desk between two cockpit states: the
/// moments worth a light or a sound. A session seen for the first time is
/// history, not news, unless it is asking for something.
struct SessionSignals {
    enum Event: Hashable {
        /// A request, a question or a wait in the agent's own UI opened.
        case needsYou
        /// A run that was going finished well.
        case done
        /// A run that was going failed.
        case failed
    }

    private var statuses: [SessionRef: SessionStatus] = [:]
    private var asks: [SessionRef: Int] = [:]

    init() {}

    /// Compares with the state seen last and remembers this one.
    mutating func observe(_ state: CockpitState) -> Set<Event> {
        var events: Set<Event> = []
        var statuses: [SessionRef: SessionStatus] = [:]
        var asks: [SessionRef: Int] = [:]
        for (ref, s) in state.sessions {
            let status = s.status
            let open = s.permissions.count + s.questions.count + (s.waitingFor == nil ? 0 : 1)
            statuses[ref] = status
            asks[ref] = open
            // One more thing to answer, also in a session that already waits.
            if open > (self.asks[ref] ?? 0) { events.insert(.needsYou) }
            // A subagent that ends is its parent's business, not yours.
            guard s.parentID == nil, let before = self.statuses[ref], before != status else { continue }
            let wasGoing = before == .running || before == .retrying || before == .needsYou
            if status == .failed { events.insert(.failed) }
            if status == .done, wasGoing { events.insert(.done) }
        }
        self.statuses = statuses
        self.asks = asks
        return events
    }
}
