import Foundation
import GlanceCore
import GlanceProtocol
@testable import GlanceRuntime
import GlanceSerial
import XCTest

/// Two boards, two images: which image goes to which board, where the images
/// are, and how a board says which one it is.
final class BoardModelTests: XCTestCase {
    var dir: URL!
    var engine: GlanceEngine?

    override func setUp() {
        dir = temporaryDirectory()
    }

    override func tearDown() {
        engine?.stop()
        engine = nil
        try? FileManager.default.removeItem(at: dir)
    }

    /// A folder laid out as docs/flash/, with the images and manifests given.
    private func flashFolder(_ name: String, _ images: [(FirmwareImages.Channel, BoardModel, String)]) throws -> URL {
        let folder = dir.appendingPathComponent(name)
        for (channel, board, version) in images {
            let image = folder.appendingPathComponent(FirmwareImages.relativePath(channel, board))
            try FileManager.default.createDirectory(at: image.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([0xE9, 0, 0, 0]).write(to: image)
            try #"{"name": "Glance", "version": "\#(version)"}"#.write(to: image.deletingLastPathComponent().appendingPathComponent("manifest.json"),
                                                                    atomically: true, encoding: .utf8)
        }
        return folder
    }

    func testImagesAreWhereDocsFlashHasThem() throws {
        XCTAssertEqual(FirmwareImages.relativePath(.stable, .esp32_2432S024), "glance-esp32-2432s024.bin", "the 2.4\" image keeps its place")
        XCTAssertEqual(FirmwareImages.relativePath(.preview, .esp32_2432S024), "preview/glance-esp32-2432s024.bin")
        XCTAssertEqual(FirmwareImages.relativePath(.stable, .esp32_2432S028), "2432s028/glance-esp32-2432s028.bin")
        XCTAssertEqual(FirmwareImages.relativePath(.preview, .esp32_2432S028), "preview/2432s028/glance-esp32-2432s028.bin")

        let folder = try flashFolder("flash", [(.stable, .esp32_2432S024, "0.4.0"), (.stable, .esp32_2432S028, "0.4.0"),
                                               (.preview, .esp32_2432S028, "0.5.0")])
        let images = FirmwareImages(folder: folder)
        XCTAssertEqual(images.version(.stable, .esp32_2432S024), "0.4.0")
        XCTAssertEqual(images.version(.preview, .esp32_2432S028), "0.5.0")
        XCTAssertNil(images.image(.preview, .esp32_2432S024), "no 2.4\" preview here")
        XCTAssertNil(images.version(.preview, .esp32_2432S024))
        XCTAssertEqual(images.image(.stable, .esp32_2432S028)?.lastPathComponent, "glance-esp32-2432s028.bin")
        XCTAssertEqual(images.channels, [.stable, .preview], "a preview for one board is a preview channel")
        XCTAssertNil(images.unavailable("preview"))
    }

    /// Without a preview folder there is one channel, and asking for the
    /// preview says what there is instead.
    func testAFolderWithOnlyStableOffersNoPreview() throws {
        let folder = try flashFolder("flash", [(.stable, .esp32_2432S024, "0.5.0"), (.stable, .esp32_2432S028, "0.5.0")])
        let images = FirmwareImages(folder: folder)
        XCTAssertEqual(images.channels, [.stable])
        XCTAssertNil(images.unavailable("stable"))
        XCTAssertEqual(images.unavailable("preview"), "there is no preview firmware, only stable (0.5.0)")
        XCTAssertEqual(images.unavailable("beta"), "there is no firmware channel \"beta\", only stable (0.5.0)")
        let empty = FirmwareImages(folder: dir.appendingPathComponent("nothing"))
        XCTAssertEqual(empty.channels, [])
        XCTAssertTrue(empty.unavailable("stable")?.hasPrefix("there is no stable firmware: there are no firmware images in ") == true)
    }

    /// The repository's own docs/flash/ holds every image the build script
    /// publishes, each with a manifest that names it: stable for both
    /// boards, and no preview.
    func testTheRepositoryPublishesAnImageForEveryBoard() throws {
        let checkout = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let images = FirmwareImages(folder: checkout.appendingPathComponent("docs/flash"))
        XCTAssertEqual(images.channels, [.stable], "the site and the apps offer one firmware")
        for channel in images.channels {
            for board in BoardModel.allCases {
                let image = try XCTUnwrap(images.image(channel, board), "\(channel) \(board.slug)")
                let data = try Data(contentsOf: image)
                XCTAssertGreaterThan(data.count, 0x10000, "\(image.path)")
                XCTAssertEqual(data[data.startIndex + 0x1000], 0xE9, "bootloader at 0x1000 in \(image.lastPathComponent)")
                XCTAssertEqual(data[data.startIndex + 0x10000], 0xE9, "app at 0x10000 in \(image.lastPathComponent)")
                let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: image.deletingLastPathComponent()
                    .appendingPathComponent("manifest.json"))) as? [String: Any])
                let parts = ((manifest["builds"] as? [[String: Any]])?.first?["parts"] as? [[String: Any]]) ?? []
                XCTAssertEqual(parts.first?["path"] as? String, image.lastPathComponent, "the manifest points at its image")
                XCTAssertEqual(parts.first?["offset"] as? Int, 0)
                XCTAssertNotNil(images.version(channel, board))
            }
        }
        XCTAssertEqual(images.version(.stable, .esp32_2432S028), images.version(.stable, .esp32_2432S024),
                       "the 2.8\" image is built from the same source as the 2.4\"")
        // The published images are the firmware the source builds: rebuild them after a version bump.
        let ini = try String(contentsOf: checkout.appendingPathComponent("firmware/platformio.ini"), encoding: .utf8)
        let source = ["MAJOR", "MINOR", "PATCH"].map { part in
            // Lines split by newline Character: a checkout with "\r\n" ends has no lone "\n".
            ini.split(whereSeparator: \.isNewline).first { $0.contains("-DGLANCE_FW_\(part)=") }
                .map { String($0.split(separator: "=").last ?? "").trimmingCharacters(in: .whitespaces) } ?? "?"
        }.joined(separator: ".")
        XCTAssertEqual(images.version(.stable, .esp32_2432S024), source, "docs/flash holds the firmware platformio.ini builds")
    }

    func testToolsLookForImagesInOrder() throws {
        let given = try flashFolder("given", [(.stable, .esp32_2432S028, "1")])
        let fromEnv = try flashFolder("env", [(.stable, .esp32_2432S024, "2")])
        let checkout = dir.appendingPathComponent("checkout")
        _ = try flashFolder("checkout/docs/flash", [(.preview, .esp32_2432S024, "3")])
        // An app bundle: Contents/MacOS/glanced next to Contents/Resources/Firmware.
        let app = dir.appendingPathComponent("Glance.app/Contents")
        _ = try flashFolder("Glance.app/Contents/Resources/Firmware", [(.stable, .esp32_2432S024, "4")])
        let exe = app.appendingPathComponent("MacOS/glanced")
        let empty = dir.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)

        func locate(_ explicit: String?, _ env: String?, _ executable: URL?) -> String? {
            FirmwareImages.locate(explicit: explicit, environment: env.map { ["GLANCE_FIRMWARE": $0] } ?? [:],
                                  executable: executable, checkout: checkout)?.lastPathComponent
        }
        XCTAssertEqual(locate(given.path, fromEnv.path, exe), "given")
        XCTAssertEqual(locate(nil, fromEnv.path, exe), "env")
        XCTAssertEqual(locate(nil, nil, exe), "Firmware")
        XCTAssertEqual(locate(nil, nil, nil), "flash", "the checkout's docs/flash")
        XCTAssertEqual(locate(nil, empty.path, exe), "Firmware", "a GLANCE_FIRMWARE without images is passed over")
        XCTAssertNil(locate(empty.path, fromEnv.path, exe), "a folder given explicitly is the only one looked in")
        XCTAssertNil(FirmwareImages.locate(explicit: nil, environment: [:], executable: nil, checkout: empty))
    }

    func testWhatIsAskedForWinsOverWhatTheBoardSays() {
        XCTAssertEqual(FirmwareImages.board(requested: nil, reported: .esp32_2432S028), .esp32_2432S028)
        XCTAssertEqual(FirmwareImages.board(requested: .esp32_2432S024, reported: nil), .esp32_2432S024)
        // A 2.8" board that was given the 2.4" image says it is a 2.4": asking is how it is put right.
        XCTAssertEqual(FirmwareImages.board(requested: .esp32_2432S028, reported: .esp32_2432S024), .esp32_2432S028)
        XCTAssertNil(FirmwareImages.board(requested: nil, reported: nil), "unknown: the caller asks")
        XCTAssertNil(FirmwareImages.mismatchWarning(chosen: .esp32_2432S028, reported: .esp32_2432S028))
        XCTAssertNil(FirmwareImages.mismatchWarning(chosen: .esp32_2432S028, reported: nil))
        let warning = FirmwareImages.mismatchWarning(chosen: .esp32_2432S024, reported: .esp32_2432S028)
        XCTAssertTrue(warning?.contains("ESP32-2432S028 (2.8\")") == true && warning?.contains("ESP32-2432S024 (2.4\")") == true, warning ?? "")
    }

    func testTheProbeReadsTheBoardFromINFO() {
        let queue = DispatchQueue(label: "test.probe")
        let board = VirtualBoard()
        board.reportedBoard = .esp32_2432S028
        let info = BoardProbe.info(over: board.makeTransport(queue: queue), queue: queue, timeout: 5)
        XCTAssertEqual(info?.boardModel, .esp32_2432S028)

        let old = VirtualBoard()
        XCTAssertEqual(BoardProbe.info(over: old.makeTransport(queue: queue), queue: queue, timeout: 5)?.boardModel, .esp32_2432S024,
                       "firmware without the board byte is a 2.4\"")

        // Nothing answers: nil after the timeout.
        let started = Date()
        XCTAssertNil(BoardProbe.info(over: SilentTransport(), queue: queue, timeout: 0.4))
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
    }

    /// A 2.8" board on a serial port (a pty here): the engine names it, the
    /// studio shows it, and the flashers pick its image.
    func testA28BoardIsNamedAndGetsItsOwnImage() throws {
        #if os(Windows)
        throw XCTSkip("plays the board on a pseudo-terminal; Windows has none without a virtual COM driver")
        #else
        let uid: [UInt8] = [0x24, 0x0a, 0xc4, 0x28, 0x28, 0x28]
        let id = "240ac4282828"
        let pty = try PTYBoard(uid: uid)
        pty.board.reportedBoard = .esp32_2432S028
        var options = testOptions(dir)
        options.serial = true
        options.portScanInterval = 0.1
        options.portLister = { [SerialDevice(path: pty.path, usb: USBIdentity(vendorID: 0x1a86, productID: 0x7523))] }
        let e = GlanceEngine(options: options)
        e.start()
        engine = e
        pty.board.boot()
        XCTAssertTrue(eventually { e.board(id)?.status == .live }, "boards: \(e.boards)")
        let firmware = try XCTUnwrap(e.board(id)?.firmware)
        XCTAssertEqual(firmware.boardModel, .esp32_2432S028)
        XCTAssertEqual(firmware.board, "ESP32-2432S028 (2.8\")")
        XCTAssertEqual(e.reportedBoard(onPort: pty.path), .esp32_2432S028)
        XCTAssertNil(e.reportedBoard(onPort: "/dev/nothing-here"))

        let folder = try flashFolder("flash", [(.stable, .esp32_2432S024, "0.4.0"), (.stable, .esp32_2432S028, "0.4.0")])
        let board = FirmwareImages.board(requested: nil, reported: e.reportedBoard(onPort: pty.path))
        XCTAssertEqual(FirmwareImages(folder: folder).image(.stable, try XCTUnwrap(board))?.path,
                       folder.appendingPathComponent("2432s028/glance-esp32-2432s028.bin").path)
        pty.unplug()
        #endif
    }
}

/// A link on which nothing ever answers.
private final class SilentTransport: ByteTransport {
    var onReceive: ((Data) -> Void)?
    var onClose: ((Error?) -> Void)?
    func write(_ data: Data) {}
    func close() {}
}
