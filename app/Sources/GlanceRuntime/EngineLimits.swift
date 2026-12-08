import Foundation
import GlanceCockpit

/// What the engine keeps for plan limits (the limits page, `docs/agents.md`):
/// the copy last written to disk and the Codex poll. Engine-queue confined.
final class EngineLimits {
    var saved: [AgentKind: PlanLimits] = [:]
    var poller: CodexLimitsPoller?
    let saveQueue = DispatchQueue(label: "glance.engine.limits", qos: .utility)
}

extension GlanceEngine.Options {
    /// Turns plan limits on as a real engine has them: the last numbers are
    /// kept in Glance's state folder and Codex is asked for its own (unless
    /// the configuration says not to). Tests, demos and screenshots leave
    /// it off, so they write nothing and start no `codex`.
    public mutating func usePlanLimits() {
        limitsFile = PlanLimitsFile.defaultURL
        codexLimits = true
    }
}

extension GlanceEngine {
    /// Puts the limits of the last run back (they show as old until new
    /// numbers arrive) and starts asking Codex.
    func startLimits() {
        if let url = options.limitsFile {
            let loaded = PlanLimitsFile.load(url)
            limitsState.saved = loaded
            if !loaded.isEmpty {
                cockpit.update { state in
                    for (kind, limits) in loaded where state.limits[kind] == nil { state.limits[kind] = limits }
                    state.revision += 1
                }
            }
        }
        updateCodexPoll()
    }

    func stopLimits() {
        limitsState.poller?.stop()
        limitsState.poller = nil
    }

    /// Starts or stops the Codex poll to match the options and the config.
    func updateCodexPoll() {
        let wanted = running && options.codexLimits && config.limits.codex
        if wanted, limitsState.poller == nil {
            let reader = options.codexLimitsReader ?? CodexLimitsPoller.system(version: "1")
            let poller = CodexLimitsPoller(store: cockpit, reader: reader)
            poller.log = { [weak self] line in self?.options.log?(line) }
            limitsState.poller = poller
            poller.start()
        } else if !wanted, let poller = limitsState.poller {
            limitsState.poller = nil
            poller.stop()
        }
    }

    /// Writes the limits when they changed, off the engine queue.
    func limitsChanged(_ state: CockpitState) {
        guard let url = options.limitsFile, state.limits != limitsState.saved else { return }
        let limits = state.limits
        limitsState.saved = limits
        let log = options.log
        limitsState.saveQueue.async {
            do {
                try PlanLimitsFile.save(limits, to: url)
            } catch {
                log?("limits: could not write \(url.path): \(error)")
            }
        }
    }
}
