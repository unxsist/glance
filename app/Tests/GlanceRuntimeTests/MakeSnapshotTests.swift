import Foundation
import GlanceControl
import GlanceCore
import XCTest

@testable import GlanceRuntime

/// What the Mac app reads and calls in-process: job snapshots, approval
/// bound to the hash it showed, and the scripted driver its demo uses.
extension MakeTests {
    func testScriptedDriverGoesThroughTheRealCheckToReady() throws {
        #if os(Windows)
        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")
        #else
        let driver = ScriptedMakeDriver(fileName: "widget.sh", source: Self.good,
                                        manifest: #"{"feasible": true, "name": "answer", "title": "Answer", "summary": "The answer."}"#, pace: 0.01)
        var o = PageMaker.Options(stateDirectory: dir.appendingPathComponent("state"), settingsURL: dir.appendingPathComponent("make.json"),
                                  glanced: URL(fileURLWithPath: "/bin/true"), driver: driver)
        o.agents = [MakeAgentInfo(kind: .claude, path: "/usr/bin/claude", version: "test")]
        o.machine = { Self.machine }
        o.check = checkOptions()
        let folder = widgets!
        let m = PageMaker(options: o, host: PageMaker.Host(widgetFolder: { folder }))
        let job = try m.start(MakeRequest(prompt: "the answer"))
        XCTAssertEqual(finish(job), .ready)

        let snap = try XCTUnwrap(m.snapshots().first)
        XCTAssertEqual(snap.id, job.id)
        XCTAssertEqual(snap.status, .ready)
        XCTAssertEqual(snap.prompt, "the answer")
        XCTAssertEqual(snap.title, "Answer")
        XCTAssertEqual(snap.name, "answer")
        XCTAssertEqual(snap.progress, 1)
        XCTAssertEqual(snap.costUSD ?? 0, 0.018, accuracy: 1e-9)
        XCTAssertEqual(snap.steps.count, 5)
        XCTAssertTrue(snap.steps.allSatisfy { $0.state == .done }, "\(snap.steps)")
        XCTAssertFalse(snap.activity.isEmpty)
        let trust = try XCTUnwrap(snap.trust)
        XCTAssertFalse(trust.sha256.isEmpty)

        XCTAssertThrowsError(try m.approve(job.id, by: "test", sha256: "0000")) { error in
            XCTAssertEqual((error as? MakeError)?.status, 409, "what was looked at must be what is installed")
        }
        XCTAssertEqual(job.read { $0.status }, .ready)
        XCTAssertEqual(try m.approve(job.id, by: "test", sha256: trust.sha256), "answer")
        XCTAssertEqual(job.snapshot().installed, "answer")
        XCTAssertTrue(FileManager.default.fileExists(atPath: widgets.appendingPathComponent("answer.sh").path))
        #endif
    }

    func testScriptedDriverStopsWhenCancelled() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let driver = ScriptedMakeDriver(fileName: "widget.sh", source: Self.good, manifest: "{}", pace: 5)
        var o = PageMaker.Options(stateDirectory: dir.appendingPathComponent("state"), settingsURL: dir.appendingPathComponent("make.json"),
                                  glanced: URL(fileURLWithPath: "/bin/true"), driver: driver)
        o.agents = [MakeAgentInfo(kind: .claude, path: "/usr/bin/claude", version: "test")]
        o.machine = { Self.machine }
        o.check = checkOptions()
        let folder = widgets!
        let m = PageMaker(options: o, host: PageMaker.Host(widgetFolder: { folder }))
        let job = try m.start(MakeRequest(prompt: "slow"))
        Thread.sleep(forTimeInterval: 0.2)
        try m.cancel(job.id)
        XCTAssertEqual(finish(job, timeout: 5), .cancelled)

        #endif

    }
}
