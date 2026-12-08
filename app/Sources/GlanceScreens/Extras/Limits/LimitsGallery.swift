import Foundation
import GlanceCockpit
import GlanceCore

extension ScreensGallery {
    /// The limits page in each state worth looking at, with invented numbers.
    static let limitsGallery: [Gallery.Entry] = {
        // The simulator's wall clock (see glance-sim): Monday 12:28 UTC.
        let now = Date(timeIntervalSince1970: 1_796_646_480)
        let utc = TimeZone(identifier: "UTC")!
        // Half a minute on top, so a reset lands inside its minute (09:00, not 08:59).
        func after(_ hours: Double) -> Double { now.timeIntervalSince1970 + (hours * 3600).rounded() + 30 }
        func screen(_ limits: [AgentKind: PlanLimits], left: Bool = false) -> Screen {
            let store = CockpitStore()
            store.update { $0.limits = limits }
            return LimitsScreen(cockpit: store, settings: MemoryPageSettings(left ? [LimitsScreen.leftKey: 1] : [:]), timeZone: utc)
        }
        func claude(_ five: Double, _ fiveLeft: Double, _ week: Double, _ weekLeft: Double, age: Double = 60) -> PlanLimits {
            PlanLimits(windows: [
                LimitWindow(name: "five_hour", usedPercent: five, resetsAt: after(fiveLeft), windowMinutes: 300),
                LimitWindow(name: "seven_day", usedPercent: week, resetsAt: after(weekLeft), windowMinutes: 10_080),
            ], receivedAt: now.addingTimeInterval(-age))
        }
        func codex(_ primary: Double, _ primaryLeft: Double, _ secondary: Double, _ secondaryLeft: Double) -> PlanLimits {
            PlanLimits(windows: [
                LimitWindow(name: "primary", usedPercent: primary, resetsAt: after(primaryLeft), windowMinutes: 300),
                LimitWindow(name: "secondary", usedPercent: secondary, resetsAt: after(secondaryLeft), windowMinutes: 10_080),
            ], receivedAt: now.addingTimeInterval(-90), plan: "plus")
        }
        return [
            Gallery.Entry("limits", "Plan limits: Claude Code and Codex, both comfortable") {
                screen([.claude: claude(24, 2.2, 41, 68.5333333), .codex: codex(34, 3.9, 12, 140.5333333)])
            },
            Gallery.Entry("limits-hot", "Plan limits: 92% of the 5-hour window with three hours to go, the week at 78%") {
                screen([.claude: claude(92, 3.05, 78, 44.5333333), .codex: codex(61, 1.2, 30, 140.5333333)])
            },
            Gallery.Entry("limits-one", "Plan limits with one agent: two large rings") {
                screen([.claude: claude(24, 2.2, 41, 68.5333333)])
            },
            Gallery.Entry("limits-one-hot", "Plan limits with one agent, close to the 5-hour limit, showing percent left") {
                screen([.claude: claude(92, 3.05, 78, 44.5333333)], left: true)
            },
            Gallery.Entry("limits-stale", "Plan limits from three hours ago: the 5-hour window has reset since") {
                screen([.claude: claude(64, -0.7666667, 41, 68.5333333, age: 3.2 * 3600)])
            },
            Gallery.Entry("limits-stale-two", "Plan limits, Claude Code's numbers old, Codex's fresh") {
                screen([.claude: claude(64, -0.7666667, 41, 68.5333333, age: 3.2 * 3600), .codex: codex(34, 3.9, 12, 140.5333333)])
            },
            Gallery.Entry("limits-empty", "Plan limits with nothing reported: how to turn it on") { screen([:]) },
        ]
    }()
}
