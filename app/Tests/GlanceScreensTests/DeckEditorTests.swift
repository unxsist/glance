import Foundation
import GlanceControl
import GlanceCore
import XCTest

@testable import GlanceScreens

/// The Mac app's deck editor: common edits without losing anything a
/// person wrote by hand.
final class DeckEditorTests: XCTestCase {
    let handWritten = """
        {
          "note": "my deck",
          "columns": 4,
          "rows": 3,
          "pages": [
            { "name": "Desk", "keys": [
              { "label": "Mute", "icon": "mute", "media": "mute", "state": "muted" },
              { "label": "Build", "icon": "code", "tone": "ok", "run": "make -j8", "cwd": "~/src/app", "timeout": 600, "x-mine": 1.50 },
              null,
              { "label": "Lamp", "http": { "url": "http://10.0.0.40/relay/0?turn=toggle" }, "hold": { "open": "http://ha.local" } }
            ] },
            { "name": "Home", "columns": 3, "rows": 2, "keys": [] }
          ]
        }
        """

    func testReadsPagesKeysAndWhatItCannotEdit() throws {
        let e = try DeckFileEditor(text: handWritten)
        XCTAssertEqual(e.pages.map(\.name), ["Desk", "Home"])
        XCTAssertEqual(e.pages[0].keys.count, 12)
        XCTAssertEqual(e.pages[1].keys.count, 6)
        XCTAssertEqual(e.pages[0].keys[0]?.kind, "media")
        XCTAssertEqual(e.pages[0].keys[0]?.extras, ["state"])
        XCTAssertEqual(e.pages[0].keys[1]?.value, "make -j8")
        XCTAssertNil(e.pages[0].keys[2])
        XCTAssertEqual(e.pages[0].keys[3]?.editable, false, "an http object is edited in the file")
        XCTAssertEqual(e.pages[0].keys[3]?.extras, ["hold"])
    }

    func testEditKeepsEverythingElse() throws {
        var e = try DeckFileEditor(text: handWritten)
        var build = try XCTUnwrap(e.pages[0].keys[1])
        build.label = "Test"
        build.icon = "test"
        build.value = "swift test"
        e.set(page: 0, slot: 1, build)
        let key = try XCTUnwrap(e.json(page: 0, slot: 1))
        XCTAssertEqual(key["run"]?.string, "swift test")
        XCTAssertEqual(key["cwd"]?.string, "~/src/app", "options of an unchanged action stay")
        XCTAssertEqual(key["timeout"], .number("600"))
        XCTAssertEqual(key["x-mine"], .number("1.50"), "unknown fields and number text stay")
        XCTAssertTrue(e.text.hasPrefix("{\n  \"note\": \"my deck\""), "key order stays")
        // It still parses as the board reads it.
        let doc = try DeckParser.parse(Data(e.text.utf8))
        XCTAssertEqual(doc.pages[0].keys[1]?.label, "Test")
        XCTAssertEqual(doc.pages[0].keys[1]?.action, .run("swift test", cwd: "~/src/app", timeout: 600))
        XCTAssertEqual(doc.pages[0].keys[3]?.hold, .open("http://ha.local"), "a key not edited is untouched")
    }

    func testChangingTheActionDropsTheOldOnesOptions() throws {
        var e = try DeckFileEditor(text: handWritten)
        var build = try XCTUnwrap(e.pages[0].keys[1])
        build.kind = "open"
        build.value = "https://ci.example.com"
        build.tone = "accent"
        e.set(page: 0, slot: 1, build)
        let key = try XCTUnwrap(e.json(page: 0, slot: 1))
        XCTAssertNil(key["run"])
        XCTAssertNil(key["cwd"])
        XCTAssertNil(key["timeout"])
        XCTAssertNil(key["tone"], "the default tone is not written")
        XCTAssertEqual(key["open"]?.string, "https://ci.example.com")
        XCTAssertEqual(key["x-mine"], .number("1.50"))
    }

    func testNewKeysClearingAndOnePageFiles() throws {
        var e = try DeckFileEditor(text: #"[{"label": "A", "page": "clock"}]"#)
        XCTAssertEqual(e.pages.count, 1)
        XCTAssertEqual(e.pages[0].name, "Deck")
        e.set(page: 0, slot: 5, DeckKeyDraft(label: "Lock", icon: "lock", tone: "warn", kind: "keys", value: "ctrl+cmd+q"))
        var doc = try DeckParser.parse(Data(e.text.utf8))
        XCTAssertEqual(doc.pages[0].keys[5]?.action, .keys(KeyChord("ctrl+cmd+q")!))
        XCTAssertEqual(doc.pages[0].keys[5]?.tone, .warn)
        XCTAssertNil(doc.pages[0].keys[3] ?? nil, "gaps before a new key")
        e.clear(page: 0, slot: 5)
        doc = try DeckParser.parse(Data(e.text.utf8))
        XCTAssertEqual(doc.pages[0].keys.compactMap { $0 }.map(\.label), ["A"])
        e.swap(page: 0, 0, 2)
        XCTAssertEqual(e.pages[0].keys[2]?.label, "A")
        XCTAssertEqual(e.addPage(name: "More"), 1)
        XCTAssertEqual(try DeckParser.parse(Data(e.text.utf8)).pages.map(\.name), ["Deck", "More"])
    }

    func testDraftKeyNeedsApprovalLikeTheBoardSaysAndStartingDeckParses() throws {
        XCTAssertTrue(DeckKeyDraft(label: "x", kind: "run", value: "ls").key.needsApproval)
        XCTAssertFalse(DeckKeyDraft(label: "x", kind: "media", value: "mute").key.needsApproval)
        let start = DeckFileEditor.starting(platform: "macos")
        XCTAssertEqual(start.pages.first?.name, "Desk")
        XCTAssertEqual(try DeckParser.parse(Data(start.text.utf8)), DeckDefaults.document(for: "macos"))
    }

    func testWriteIsAtomicAndNeverWritableByOthers() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glance-deck-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("deck.json")
        try DeckFileEditor.write("{}\n", to: url)
        #if os(Windows)
        // No modes there: the file takes its folder's access list, also when
        // it replaces one that let others write.
        XCTAssertNil(DeckFileTrust.problem(with: url))
        try icacls(url.path, "/grant", "*S-1-1-0:(W)")
        XCTAssertEqual(DeckFileTrust.problem(with: url), "deck file is writable by everyone")
        try DeckFileEditor.write("[]\n", to: url)
        XCTAssertNil(DeckFileTrust.problem(with: url))
        #else
        XCTAssertEqual(try perms(url), 0o600)
        XCTAssertNil(DeckFileTrust.problem(with: url))
        try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: url.path)
        try DeckFileEditor.write("[]\n", to: url)
        XCTAssertEqual(try perms(url), 0o644)
        #endif
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "[]\n")
    }

    func testAnEditShowsOnTheNextDrawNotTwoSecondsLater() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glance-deck-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("deck.json")
        try DeckFileEditor.write(#"[{"label": "One", "page": "clock"}]"#, to: url)
        let source = DeckSource(file: url, defaults: DeckDocument(pages: []))
        source.refresh(at: 100)
        XCTAssertEqual(source.document.pages.first?.keys.first??.label, "One")
        // Within the two-second check interval only the change notice makes it look.
        try DeckFileEditor.write(#"[{"label": "Two", "page": "clock"}]"#, to: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: url.path)
        source.refresh(at: 100.5)
        DeckScreen.fileChanged()
        source.refresh(at: 100.6)
        XCTAssertEqual(source.document.pages.first?.keys.first??.label, "Two")
    }

    private func perms(_ url: URL) throws -> Int {
        try ((FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1) & 0o777
    }
}
