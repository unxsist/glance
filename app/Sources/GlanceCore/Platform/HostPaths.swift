import Foundation

/// Path rules that hold on every system, kept apart from the system calls
/// so they can be tested anywhere.
public enum HostPaths {
    /// True when `path` can stand unquoted as the command word of a line that
    /// cmd.exe and PowerShell both parse the same way: letters, digits and
    /// `\ / : . _ - ~` only. A space, `&`, `(`, `'`, `$`, `%` and the like mean
    /// something to one of the two shells.
    public static func isPlainCommandWord(_ path: String) -> Bool {
        !path.isEmpty && path.unicodeScalars.allSatisfy {
            ($0.properties.isAlphabetic || ("0"..."9").contains($0)) && $0.value < 0x2000 || "\\/:._-~".unicodeScalars.contains($0)
        }
    }

    /// `path` as such a word: itself when it is one, else `shortForm(path)`
    /// (Windows' 8.3 name) when that is one. Nil when neither is.
    public static func commandWord(_ path: String, shortForm: (String) -> String?) -> String? {
        if isPlainCommandWord(path) { return path }
        guard let short = shortForm(path), isPlainCommandWord(short) else { return nil }
        return short
    }

    /// The last component of a path written with `/` or `\` separators.
    public static func lastComponent(_ path: String) -> String {
        String(path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last ?? Substring(path))
    }
}
