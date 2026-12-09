import XCTest

@testable import GlanceCore

final class HostPathsTests: XCTestCase {
    /// Short names as Windows gives them: every long component shortened.
    static let shortNames = [
        "C:\\Program Files\\Glance\\glancectl.exe": "C:\\PROGRA~1\\Glance\\GLANCE~1.EXE",
        "C:\\Program Files\\Glance": "C:\\PROGRA~1\\Glance",
        "C:\\Users\\Jan de Vries\\AppData\\Local\\Programs\\Glance\\glance ctl.exe": "C:\\Users\\JANDEV~1\\AppData\\Local\\Programs\\Glance\\GLANCE~1.EXE",
        "C:\\Users\\Jan de Vries\\AppData\\Local\\Programs\\Glance": "C:\\Users\\JANDEV~1\\AppData\\Local\\Programs\\Glance",
    ]

    func testACommandWordKeepsTheProgramsOwnName() {
        let short: (String) -> String? = { Self.shortNames[$0] }
        XCTAssertEqual(HostPaths.commandWord("C:\\Glance\\glancectl.exe", shortForm: short), "C:\\Glance\\glancectl.exe")
        XCTAssertEqual(HostPaths.commandWord("C:\\Program Files\\Glance\\glancectl.exe", shortForm: short), "C:\\PROGRA~1\\Glance\\glancectl.exe")
        // A file name that cannot stand as it is: the whole short form.
        XCTAssertEqual(HostPaths.commandWord("C:\\Users\\Jan de Vries\\AppData\\Local\\Programs\\Glance\\glance ctl.exe", shortForm: short),
                       "C:\\Users\\JANDEV~1\\AppData\\Local\\Programs\\Glance\\GLANCE~1.EXE")
        // No short names on this volume.
        XCTAssertNil(HostPaths.commandWord("C:\\Program Files\\Glance\\glancectl.exe", shortForm: { _ in nil }))
        XCTAssertTrue(HostPaths.isPlainCommandWord("C:/PROGRA~1/Glance/glancectl.exe"))
        XCTAssertFalse(HostPaths.isPlainCommandWord("C:\\Program Files\\Glance\\glancectl.exe"))
    }
}
