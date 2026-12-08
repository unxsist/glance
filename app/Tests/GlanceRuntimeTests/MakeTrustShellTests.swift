import XCTest
@testable import GlanceRuntime

final class MakeTrustShellTests: XCTestCase {
    /// sed and awk programs and here-documents are data, not programs.
    func testShellProgramsSkipQuotedTextAndHereDocuments() {
        let source = """
            #!/bin/sh
            # glance: interval=60
            up=$(uptime | sed -E 's/.*up +//; s/, *[0-9]+ users?.*//; s/,.*//' | tr -s ' ' | tr '[:lower:]' '[:upper:]')
            used=$(df -k / | awk 'NR==2 { gsub("%", "", $5); print $5 }')
            cat <<JSON
            [{"op":"text","text":"$up $(date +%H:%M)"}]
            JSON
            echo
            """
        let trust = MakeTrust.analyze(source: source, fileName: "w.sh")
        XCTAssertEqual(trust.programs, ["uptime", "sed", "tr", "df", "awk", "cat", "date"])
    }
}
