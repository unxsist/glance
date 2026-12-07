import Foundation

/// Compact number formatting shared by the app and, later, the board screens,
/// where every character of width counts.
public enum Format {
    /// `950`, `12.3k`, `4.5M`.
    public static func tokens(_ value: Double) -> String {
        switch value {
        case ..<1_000: return String(Int(value.rounded()))
        case ..<999_950: return trimmed(value / 1_000) + "k"
        default: return trimmed(value / 1_000_000) + "M"
        }
    }

    /// `$0.00`, `$1.25`, `$12.5`, `$340`.
    public static func cost(_ dollars: Double) -> String {
        switch dollars {
        case ..<10: return "$" + String(format: "%.2f", dollars)
        case ..<100: return "$" + String(format: "%.1f", dollars)
        default: return "$" + String(Int(dollars.rounded()))
        }
    }

    private static func trimmed(_ value: Double) -> String {
        let text = String(format: "%.1f", value)
        return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
    }
}
