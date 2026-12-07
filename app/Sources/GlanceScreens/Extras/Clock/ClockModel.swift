import Foundation
import GlanceCockpit
import GlanceCore

/// The clock's faces, in tap order.
public enum ClockFace: Int, CaseIterable, Sendable {
    /// Big digits, date, seconds rail and a one-line agent summary.
    case digital
    /// Hours, minutes and seconds as concentric orbits.
    case orbital
    /// Binary-coded decimal columns, for the people who read those.
    case binary
    /// Dim and minimal, for the evening.
    case night

    public var next: ClockFace { ClockFace(rawValue: (rawValue + 1) % ClockFace.allCases.count)! }

    public var label: String {
        switch self {
        case .digital: return "DIGITAL"
        case .orbital: return "ORBITAL"
        case .binary: return "BINARY"
        case .night: return "NIGHT"
        }
    }
}

/// Everything the clock shows as text, separated from drawing so it can be
/// tested without rendering.
public struct ClockModel {
    public var calendar: Calendar
    public var use24Hour: Bool

    public init(timeZone: TimeZone = .current, use24Hour: Bool = true) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4  // ISO 8601 weeks
        self.calendar = calendar
        self.use24Hour = use24Hour
    }

    public struct Parts: Equatable {
        public var hour: Int  // 0...23
        public var minute: Int
        public var second: Int
        public var weekday: Int  // 1 = Sunday
        public var day: Int
        public var month: Int
        public var year: Int
        public var week: Int
        /// Fraction of the current second, for smooth sweeps.
        public var fraction: Double
    }

    public func parts(_ date: Date) -> Parts {
        let c = calendar.dateComponents([.hour, .minute, .second, .weekday, .day, .month, .year, .weekOfYear, .nanosecond], from: date)
        let whole = date.timeIntervalSince1970.rounded(.down)
        return Parts(
            hour: c.hour ?? 0, minute: c.minute ?? 0, second: c.second ?? 0, weekday: c.weekday ?? 1,
            day: c.day ?? 1, month: c.month ?? 1, year: c.year ?? 2000, week: c.weekOfYear ?? 1,
            fraction: date.timeIntervalSince1970 - whole
        )
    }

    /// `"09:41"` in 24-hour mode, `"9:41"` in 12-hour mode.
    public func hoursMinutes(_ date: Date) -> String {
        let p = parts(date)
        if use24Hour { return String(format: "%02d:%02d", p.hour, p.minute) }
        let h = p.hour % 12 == 0 ? 12 : p.hour % 12
        return String(format: "%d:%02d", h, p.minute)
    }

    /// `"AM"`/`"PM"` in 12-hour mode, nil in 24-hour mode.
    public func meridiem(_ date: Date) -> String? {
        use24Hour ? nil : (parts(date).hour < 12 ? "AM" : "PM")
    }

    public func seconds(_ date: Date) -> String { String(format: "%02d", parts(date).second) }

    static let weekdays = ["SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"]
    static let weekdaysLong = ["SUNDAY", "MONDAY", "TUESDAY", "WEDNESDAY", "THURSDAY", "FRIDAY", "SATURDAY"]
    static let months = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]

    /// `"MONDAY 07 DEC"`.
    public func dateLine(_ date: Date) -> String {
        let p = parts(date)
        return "\(ClockModel.weekdaysLong[p.weekday - 1]) \(String(format: "%02d", p.day)) \(ClockModel.months[p.month - 1])"
    }

    /// `"MON 07 DEC"`.
    public func shortDate(_ date: Date) -> String {
        let p = parts(date)
        return "\(ClockModel.weekdays[p.weekday - 1]) \(String(format: "%02d", p.day)) \(ClockModel.months[p.month - 1])"
    }

    public func weekday(_ date: Date) -> String { ClockModel.weekdays[parts(date).weekday - 1] }
    public func month(_ date: Date) -> String { ClockModel.months[parts(date).month - 1] }

    /// `"UTC+1"`, `"UTC-3:30"`, `"UTC"`.
    public func zoneLabel(_ date: Date) -> String {
        let offset = calendar.timeZone.secondsFromGMT(for: date)
        if offset == 0 { return "UTC" }
        let sign = offset < 0 ? "-" : "+"
        let m = abs(offset) / 60
        return m % 60 == 0 ? "UTC\(sign)\(m / 60)" : "UTC\(sign)\(m / 60):" + String(format: "%02d", m % 60)
    }

    /// Binary-coded decimal digits of HH MM SS: six values with 2, 4, 3, 4, 3
    /// and 4 bits (24-hour time, the only way binary clocks make sense).
    public func bcd(_ date: Date) -> [Int] {
        let p = parts(date)
        return [p.hour / 10, p.hour % 10, p.minute / 10, p.minute % 10, p.second / 10, p.second % 10]
    }

    static let bcdBits = [2, 4, 3, 4, 3, 4]
}

/// The one-line state of the agents for the clock: what needs you, what
/// runs, what it costs.
public struct AgentSummary: Equatable {
    public enum Mood: Equatable { case offline, idle, running, needsYou }

    public var mood: Mood
    public var text: String
    public var running: Int
    public var waiting: Int

    public init(_ state: CockpitState) {
        running = state.runningCount
        waiting = state.attentionCount
        let live = state.hosts.contains { $0.connection.isLive }
        let rate = state.costPerHourNow
        let burn = rate >= 0.005 ? " · " + Format.cost(rate) + "/H" : ""
        if !live && state.sessions.isEmpty {
            mood = .offline
            text = state.hosts.isEmpty ? "NO AGENT HOSTS" : "AGENTS OFFLINE"
        } else if waiting > 0 {
            mood = .needsYou
            text = "\(waiting) NEED\(waiting == 1 ? "S" : "") YOU" + (running > 0 ? " · \(running) RUNNING" : "") + burn
        } else if running > 0 {
            mood = .running
            text = "\(running) AGENT\(running == 1 ? "" : "S") RUNNING" + burn
        } else {
            mood = .idle
            text = "ALL AGENTS IDLE · " + Format.cost(state.totalCost) + " SPENT"
        }
    }

    public var icon: String {
        switch mood {
        case .offline: return "link"
        case .idle: return "idle"
        case .running: return "running"
        case .needsYou: return "needs-you"
        }
    }
}
