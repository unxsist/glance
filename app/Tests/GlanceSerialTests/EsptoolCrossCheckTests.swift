import Foundation
import XCTest

@testable import GlanceSerial

#if os(Windows)
final class EsptoolCrossCheckTests: XCTestCase {
    func testNotOnWindows() throws {
        throw XCTSkip("runs esptool against a simulated ROM on a pseudo-terminal; Windows has none without a virtual COM driver")
    }
}
#else
/// Runs the real esptool (when installed, e.g. `uv tool install esptool`)
/// against `SimulatedROM`, then the Glance flasher against a fresh one, and
/// compares. This checks the simulator against esptool's behaviour and the
/// flasher's bytes against esptool's, frame for frame. It still never touches
/// a chip.
final class EsptoolCrossCheckTests: XCTestCase {
    static var esptool: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [ProcessInfo.processInfo.environment["ESPTOOL"], "\(home)/.local/bin/esptool", "/usr/local/bin/esptool",
                          "/opt/homebrew/bin/esptool", "/usr/bin/esptool"]
        return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private struct Run {
        var frames: [Data]
        var requests: [ESPRequest]
        var violations: [String]
        var flash: [UInt8]
        var output: String
    }

    private func runEsptool(_ esptool: String, image: URL, offset: UInt32, compress: Bool, baud: Int = 115_200) throws -> Run {
        let pty = try PseudoTerminal()
        let rom = SimulatedROM(pty: pty)
        rom.start()
        defer { rom.stop() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: esptool)
        process.arguments = ["--chip", "esp32", "--port", pty.slavePath, "--baud", String(baud),
                             "--before", "no-reset", "--after", "no-reset", "--no-stub", "--connect-attempts", "2",
                             "write-flash", "--flash-size", "4MB"] + (compress ? ["--compress"] : ["--no-compress"])
            + [String(format: "0x%x", offset), image.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, output)
        Thread.sleep(forTimeInterval: 0.1)
        let size = (try? Data(contentsOf: image).count) ?? 0
        return Run(frames: rom.rawFrames, requests: rom.requests, violations: rom.violations,
                   flash: rom.flashContents(at: Int(offset), count: size), output: output)
    }

    private func runGlance(image: Data, offset: UInt32, compress: Bool, baud: Int? = nil) throws -> Run {
        let pty = try PseudoTerminal()
        let rom = SimulatedROM(pty: pty)
        rom.start()
        defer { rom.stop() }
        let port = try SerialPort(path: pty.slavePath, options: .init(baudRate: 115_200))
        defer { port.close() }
        var options = ESP32Flasher.Options()
        options.before = .noReset
        options.after = .stayInBootloader
        options.transferBaudRate = baud
        options.compress = compress
        let flasher = ESP32Flasher(link: port, options: options)
        try flasher.flash([.init(offset: offset, data: image)])
        flasher.finish()
        return Run(frames: rom.rawFrames, requests: rom.requests, violations: rom.violations,
                   flash: rom.flashContents(at: Int(offset), count: image.count), output: "")
    }

    private func frames(_ run: Run, _ commands: Set<ESPCommand>) -> [Data] {
        run.frames.filter { frame in
            var decoder = SLIPDecoder()
            guard case let .packet(p)? = decoder.feed(frame).first, let command = ESPRequest.decode(p)?.command else { return false }
            return commands.contains(command)
        }
    }

    func testUncompressedWriteIsByteIdenticalToEsptool() throws {
        guard let esptool = Self.esptool else { throw XCTSkip("esptool not installed") }
        // Not starting with 0xE9, so esptool leaves the image header alone.
        let image = DeflateTests.firmwareLike(10_000, seed: 11) + Data([0xC0, 0xDB, 0xC0])   // odd length, SLIP-special bytes
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("glance-xcheck-\(getpid()).bin")
        try image.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let theirs = try runEsptool(esptool, image: file, offset: 0x10000, compress: false)
        XCTAssertEqual(theirs.violations, [], "esptool did something the simulator rejects:\n\(theirs.output)")
        XCTAssertTrue(theirs.flash == [UInt8](image), "esptool's image did not arrive intact in the simulator")

        let ours = try runGlance(image: image, offset: 0x10000, compress: false)
        XCTAssertEqual(ours.violations, [])
        XCTAssertTrue(ours.flash == [UInt8](image))

        // Same frames on the wire for the parts that define the write.
        let compared: Set<ESPCommand> = [.sync, .spiAttach, .spiSetParams, .flashBegin, .flashData, .spiFlashMD5]
        let a = frames(theirs, compared), b = frames(ours, compared)
        XCTAssertEqual(a.count, b.count, "frame counts differ")
        // esptool may sync more than once; compare from the last SYNC on.
        XCTAssertEqual(Array(a.suffix(b.count - 1)), Array(b.dropFirst()), "frames differ from esptool's")
        XCTAssertEqual(a.first, b.first, "SYNC frame differs")

        // Commands esptool used that the Glance flasher does not, for the record.
        let extra = Set(theirs.requests.compactMap(\.command)).subtracting(ours.requests.compactMap(\.command))
        print("esptool also sent: \(extra.map(\.name).sorted())")
    }

    func testCompressedWriteMatchesEsptoolsFraming() throws {
        guard let esptool = Self.esptool else { throw XCTSkip("esptool not installed") }
        let image = DeflateTests.firmwareLike(120_000, seed: 12)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("glance-xcheck-z-\(getpid()).bin")
        try image.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        // pyserial sets rates above 230400 on macOS with IOSSIOSPEED, which
        // pseudo-terminals refuse, so there the faster rate is a standard one.
        #if canImport(Darwin)
        let fast = 230_400
        #else
        let fast = 921_600
        #endif
        let theirs = try runEsptool(esptool, image: file, offset: 0x10000, compress: true, baud: fast)
        XCTAssertEqual(theirs.violations, [], theirs.output)
        XCTAssertTrue(theirs.flash == [UInt8](image), "esptool's compressed image did not arrive intact")

        let ours = try runGlance(image: image, offset: 0x10000, compress: true, baud: fast)
        XCTAssertEqual(ours.violations, [])
        XCTAssertTrue(ours.flash == [UInt8](image))

        // zlib's output differs from ours, so compare the BEGIN parameters
        // that do not depend on it, and the MD5 request exactly.
        func begin(_ run: Run) -> [UInt32] {
            guard let r = run.requests.first(where: { $0.command == .flashDeflBegin }) else { return [] }
            return [r.data.le32(at: 0), r.data.le32(at: 8), r.data.le32(at: 12)]
        }
        XCTAssertEqual(begin(theirs), begin(ours), "erase size, block size, offset")
        let baudChange = { (run: Run) in run.requests.first { $0.command == .changeBaudRate } }
        XCTAssertNotNil(baudChange(ours))
        XCTAssertEqual(baudChange(theirs).map { [UInt8]($0.data) }, baudChange(ours).map { [UInt8]($0.data) }, "CHANGE_BAUDRATE differs")
        XCTAssertEqual(theirs.requests.last(where: { $0.command == .spiFlashMD5 }), ours.requests.last(where: { $0.command == .spiFlashMD5 }))
        let theirBlocks = theirs.requests.filter { $0.command == .flashDeflData }
        let ourBlocks = ours.requests.filter { $0.command == .flashDeflData }
        XCTAssertTrue(theirBlocks.dropLast().allSatisfy { $0.data.count == 16 + 1024 })
        XCTAssertTrue(ourBlocks.dropLast().allSatisfy { $0.data.count == 16 + 1024 })
        print("compressed size: esptool \(theirBlocks.reduce(0) { $0 + $1.data.count - 16 }), glance \(ourBlocks.reduce(0) { $0 + $1.data.count - 16 })")
    }
}
#endif
