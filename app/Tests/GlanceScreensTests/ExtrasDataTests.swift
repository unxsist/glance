import Foundation
import GlanceCore
import XCTest

@testable import GlanceScreens

// MARK: System stats

final class ExtrasStatsTests: XCTestCase {
    static let stat1 = """
        cpu  1000 50 500 8000 200 10 40 30 0 0
        cpu0 600 25 250 3900 100 5 20 15 0 0
        cpu1 400 25 250 4100 100 5 20 15 0 0
        intr 123456 1 2 3
        ctxt 987654
        """
    // cpu0 then busy +300 of +400; cpu1 idle +100 of +100.
    static let stat2 = """
        cpu  1300 50 500 8200 200 10 40 30 0 0
        cpu0 900 25 250 4000 100 5 20 15 0 0
        cpu1 400 25 250 4200 100 5 20 15 0 0
        """
    static let meminfo = """
        MemTotal:       16303252 kB
        MemFree:         1203416 kB
        MemAvailable:    8151626 kB
        Buffers:          402712 kB
        Cached:          6111628 kB
        SwapTotal:       8388604 kB
        """
    static func netdev(rx: UInt64, tx: UInt64) -> String {
        """
        Inter-|   Receive                                                |  Transmit
         face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
            lo: 999999999  1000    0    0    0     0          0         0 999999999  1000    0    0    0     0       0          0
          eth0: \(rx)  5000    0    0    0     0          0         0 \(tx)  4000    0    0    0     0       0          0
        veth12ab: 777777  50    0    0    0     0          0         0  888888  40    0    0    0     0       0          0
        wlan0: 1000  10    0    0    0     0          0         0  2000  20    0    0    0     0       0          0
        """
    }

    func testParsesProcFiles() {
        let cpu = ProcParser.cpu(Self.stat1)
        XCTAssertEqual(cpu.cores.count, 2)
        XCTAssertEqual(cpu.total, CPUTicks(busy: 1000 + 50 + 500 + 10 + 40, idle: 8200))
        let memory = ProcParser.memory(Self.meminfo)
        XCTAssertEqual(memory.total, 16_303_252 * 1024)
        XCTAssertEqual(memory.used, (16_303_252 - 8_151_626) * 1024)
        // Old kernels without MemAvailable: free + buffers + cache.
        XCTAssertEqual(ProcParser.memory("MemTotal: 100 kB\nMemFree: 10 kB\nBuffers: 5 kB\nCached: 25 kB").used, 60 * 1024)
        let net = ProcParser.network(Self.netdev(rx: 5_000_000, tx: 1_000_000))
        XCTAssertEqual(net.received, 5_001_000, "loopback and veth are left out")
        XCTAssertEqual(net.sent, 1_002_000)
        XCTAssertEqual(ProcParser.load("2.41 1.98 1.50 3/1234 5678\n"), 2.41)
        XCTAssertEqual(ProcParser.uptime("273846.52 2011234.10\n"), 273_846.52)
        XCTAssertTrue(ProcParser.isVirtualInterface("docker0"))
        XCTAssertFalse(ProcParser.isVirtualInterface("enp3s0"))

        XCTAssertEqual(ProcParser.battery(capacity: "82\n", status: "Charging\n")?.level, 0.82)
        XCTAssertEqual(ProcParser.battery(capacity: "100", status: "Full")?.charging, true)
        XCTAssertEqual(ProcParser.battery(capacity: "40", status: "Discharging")?.charging, false)
        XCTAssertNil(ProcParser.battery(capacity: nil, status: "Full"))
    }

    func testCPUUsage() {
        XCTAssertEqual(CPUTicks(busy: 300, idle: 100).usage(since: CPUTicks(busy: 0, idle: 0)), 0.75)
        XCTAssertEqual(CPUTicks(busy: 5, idle: 5).usage(since: CPUTicks(busy: 5, idle: 5)), 0)
        XCTAssertEqual(CPUTicks(busy: 1, idle: 1).usage(since: CPUTicks(busy: 5, idle: 5)), 0, "counter reset")
    }

    func testLinuxSourceOnAFixtureTree() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("glance-proc-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func write(_ path: String, _ text: String) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        try write("proc/stat", Self.stat1)
        try write("proc/meminfo", Self.meminfo)
        try write("proc/net/dev", Self.netdev(rx: 5_000_000, tx: 1_000_000))
        try write("proc/loadavg", "1.25 1.00 0.75 2/300 4000\n")
        try write("proc/uptime", "90061.5 100.0\n")
        try write("proc/sys/kernel/hostname", "devbox\n")
        try write("sys/class/power_supply/AC/type", "Mains\n")
        try write("sys/class/power_supply/BAT0/type", "Battery\n")
        try write("sys/class/power_supply/BAT0/capacity", "57\n")
        try write("sys/class/power_supply/BAT0/status", "Discharging\n")

        var clock = 100.0
        let source = LinuxSystemStats(root: root, clock: { clock })
        let first = source.sample()
        XCTAssertEqual(first.hostname, "devbox")
        XCTAssertEqual(first.cores, [0, 0], "no rate before a second reading")
        XCTAssertEqual(first.networkDown, 0)
        XCTAssertEqual(first.battery, 0.57)
        XCTAssertEqual(first.charging, false)
        XCTAssertEqual(first.loadAverage, 1.25)
        XCTAssertEqual(first.uptime, 90061.5)

        try write("proc/stat", Self.stat2)
        try write("proc/net/dev", Self.netdev(rx: 7_000_000, tx: 1_500_000))
        clock += 2
        let second = source.sample()
        XCTAssertEqual(second.cores[0], 0.75, accuracy: 1e-9)
        XCTAssertEqual(second.cores[1], 0, accuracy: 1e-9)
        XCTAssertEqual(second.cpu, 300.0 / 500.0, accuracy: 1e-9)
        XCTAssertEqual(second.networkDown, 1_000_000, accuracy: 1e-6)
        XCTAssertEqual(second.networkUp, 250_000, accuracy: 1e-6)
        XCTAssertEqual(second.memoryTotal, 16_303_252 * 1024)
    }

    #if os(Linux)
    /// Runs the real source against this machine's /proc.
    func testLinuxSourceOnThisMachine() throws {
        let source = makePlatformSystemStats()
        XCTAssertTrue(source is LinuxSystemStats)
        _ = source.sample()
        // Burn a little CPU so the second reading has something to show.
        var x = 0.0
        let end = Date().addingTimeInterval(0.3)
        while Date() < end { x += sin(x) + 1 }
        let s = source.sample()
        XCTAssertFalse(s.hostname.isEmpty)
        XCTAssertEqual(s.cores.count, ProcessInfo.processInfo.processorCount)
        XCTAssertGreaterThan(s.cpu, 0)
        XCTAssertTrue(s.cores.allSatisfy { (0...1).contains($0) })
        XCTAssertEqual(s.memoryTotal, ProcessInfo.processInfo.physicalMemory, accuracy: s.memoryTotal / 20)
        XCTAssertGreaterThan(s.memoryUsed, 0)
        XCTAssertLessThan(s.memoryUsed, s.memoryTotal)
        XCTAssertGreaterThan(s.uptime, 0)
        XCTAssertGreaterThanOrEqual(s.networkDown, 0)
        XCTAssertGreaterThan(x, 0)
    }
    #endif

    func testVitalsHistory() {
        var h = VitalsHistory()
        var s = SystemSample()
        s.memoryTotal = 100
        s.memoryUsed = 25
        s.networkDown = 50_000
        for _ in 0..<70 { h.add(s) }
        XCTAssertEqual(h.count, 70)
        XCTAssertEqual(h.memory.values.count, 60, "keeps one minute")
        XCTAssertEqual(h.memory.last, 0.25)
        XCTAssertEqual(h.networkScale, 50_000)
    }
}

// MARK: GIF

final class ExtrasGIFTests: XCTestCase {
    /// A 4x3, two-frame GIF89a written by ImageMagick: a red frame with
    /// "restore to background" disposal, then a 2x2 blue frame at (1,1)
    /// whose top-left pixel is transparent, and a NETSCAPE loop. Expected
    /// pixels are from `magick tiny.gif -coalesce rgba:-`.
    static let tiny = "R0lGODlhBAADAPAAAP8AAAAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQICgAAACwAAAAABAADAAACA4SPVgAh+QQFFAAAACwBAAEAAgACAIAAAAAAAP8CAkReADs="

    func testDecodesAFixture() throws {
        let gif = try GIFDecoder.decode(Data(base64Encoded: Self.tiny)!)
        XCTAssertEqual(gif.width, 4)
        XCTAssertEqual(gif.height, 3)
        XCTAssertEqual(gif.frames.count, 2)
        XCTAssertEqual(gif.loopCount, 0)
        XCTAssertEqual(gif.frames.map(\.delay), [0.1, 0.2])
        let red: UInt32 = 0xFF00_00FF, blue: UInt32 = 0x0000_FFFF
        XCTAssertEqual(gif.frames[0].bitmap.pixels, Array(repeating: red, count: 12))
        // Frame 1 was disposed to transparency; frame 2 paints three blue
        // pixels of its 2x2 square at (1,1), the fourth is transparent.
        var expected = Array(repeating: UInt32(0), count: 12)
        expected[1 * 4 + 2] = blue
        expected[2 * 4 + 1] = blue
        expected[2 * 4 + 2] = blue
        XCTAssertEqual(gif.frames[1].bitmap.pixels, expected)
        XCTAssertEqual(gif.duration, 0.3, accuracy: 1e-9)
        XCTAssertEqual(gif.frameIndex(at: 0.05), 0)
        XCTAssertEqual(gif.frameIndex(at: 0.15), 1)
        XCTAssertEqual(gif.frameIndex(at: 0.35), 0, "loops")
    }

    func testRejectsAndSurvivesBadInput() throws {
        XCTAssertThrowsError(try GIFDecoder.decode(Data("PNG not a gif".utf8))) { XCTAssertEqual($0 as? GIFError, .notGIF) }
        XCTAssertThrowsError(try GIFDecoder.decode(Data("GIF89a".utf8))) { XCTAssertEqual($0 as? GIFError, .truncated) }
        let good = [UInt8](Data(base64Encoded: Self.tiny)!)
        // Every truncation either throws or yields frames; none traps.
        for n in 0..<good.count {
            if let gif = try? GIFDecoder.decode(Data(good.prefix(n))) {
                XCTAssertFalse(gif.frames.isEmpty)
            }
        }
        // Random corruption of the body never traps.
        var rng = XRandom(seed: 99)
        for _ in 0..<500 {
            var bytes = good
            for _ in 0..<3 { bytes[13 + rng.int(0..<(bytes.count - 13))] = UInt8(rng.int(0..<256)) }
            _ = try? GIFDecoder.decode(Data(bytes))
        }
        XCTAssertEqual(GIFDecoder.interlacedRows(10), [0, 8, 4, 2, 6, 1, 3, 5, 7, 9])
    }

    /// Writes GIFs with ImageMagick covering partial frames, every disposal
    /// method, transparency, interlacing, local colour tables, tiny and full
    /// palettes and a large LZW stream, then compares every decoded frame
    /// with ImageMagick's own `-coalesce` output. Skipped without `magick`.
    func testAgainstImageMagick() throws {
        guard let magick = Self.which("magick") else { throw XCTSkip("ImageMagick not installed") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glance-gif-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let cases: [(String, [String])] = [
            ("plasma-interlaced", ["-seed", "3", "-size", "50x33", "plasma:", "-interlace", "GIF"]),
            ("large-lzw", ["-seed", "5", "-size", "300x200", "plasma:fractal", "-colors", "256"]),
            ("two-colours", ["-size", "37x23", "xc:black", "-fill", "white", "-draw", "rectangle 5,5 20,15", "-colors", "2"]),
            // Each frame in its own parentheses with -repage: a bare -page is
            // a global setting in ImageMagick 7 and would move every frame.
            ("disposals", [
                "(", "-size", "40x30", "xc:navy", "-set", "dispose", "none", "-set", "delay", "7", ")",
                "(", "-size", "10x8", "xc:yellow", "-set", "dispose", "background", "-set", "delay", "0", "-repage", "40x30+5+4", ")",
                "(", "-size", "12x12", "xc:red", "-set", "dispose", "previous", "-set", "delay", "25", "-repage", "40x30+20+10", ")",
                "(", "-size", "8x8", "xc:none", "-fill", "lime", "-draw", "rectangle 2,2 5,5",
                "-set", "dispose", "none", "-set", "delay", "3", "-repage", "40x30+2+2", ")",
                "(", "-size", "6x6", "xc:white", "-set", "dispose", "none", "-set", "delay", "3", "-repage", "40x30+30+20", ")",
                "-loop", "3",
            ]),
            ("local-tables", [
                "-delay", "10", "-seed", "1", "-size", "32x24", "plasma:red-yellow",
                "-seed", "2", "-size", "32x24", "plasma:blue-green",
                "-seed", "3", "-size", "32x24", "plasma:white-black",
            ]),
        ]
        for (name, args) in cases {
            let gifURL = dir.appendingPathComponent(name + ".gif")
            try Self.run(magick, args + [gifURL.path])
            let gif = try GIFDecoder.decode(Data(contentsOf: gifURL))
            let raw = try Self.run(magick, [gifURL.path, "-coalesce", "-depth", "8", "rgba:-"])
            let frameBytes = gif.width * gif.height * 4
            XCTAssertEqual(raw.count, frameBytes * gif.frames.count, "\(name): frame count")
            let delays = String(decoding: try Self.run(magick, ["identify", "-format", "%T\n", gifURL.path]), as: UTF8.self)
                .split(separator: "\n").compactMap { Int($0) }
            XCTAssertEqual(gif.frames.map(\.delay), delays.map { GIFDecoder.delay(centiseconds: $0) }, "\(name): delays")
            for (f, frame) in gif.frames.enumerated() where (f + 1) * frameBytes <= raw.count {
                var mismatches = 0
                for i in 0..<(gif.width * gif.height) {
                    let o = f * frameBytes + i * 4
                    let ma = raw[o + 3]
                    let p = frame.bitmap.pixels[i]
                    let a = UInt8(p & 0xFF)
                    // Fully transparent pixels may carry any colour.
                    if ma == 0 && a == 0 { continue }
                    if a != ma || UInt8(p >> 24) != raw[o] || UInt8((p >> 16) & 0xFF) != raw[o + 1] || UInt8((p >> 8) & 0xFF) != raw[o + 2] {
                        mismatches += 1
                    }
                }
                XCTAssertEqual(mismatches, 0, "\(name) frame \(f)")
            }
            // ImageMagick writes `-loop N` as N-1 repeats in the NETSCAPE block.
            if name == "disposals" { XCTAssertEqual(gif.loopCount, 2) }
        }
    }

    static func which(_ tool: String) -> String? {
        for dir in (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin").split(separator: ":") {
            let path = "\(dir)/\(tool)"
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    @discardableResult
    static func run(_ tool: String, _ args: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "magick", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: args.joined(separator: " ")])
        }
        return data
    }
}

// MARK: Media

final class ExtrasMediaTests: XCTestCase {
    func testOrdersFilesNaturallyAndSkipsTheRest() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glance-media-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for name in ["img10.png", "img2.png", "A.gif", ".hidden.png", "notes.txt", "b.QOI", "img1.PNG"] {
            try Data().write(to: dir.appendingPathComponent(name))
        }
        let library = MediaLibrary(directory: dir, rescanInterval: 5)
        XCTAssertEqual(library.files.map(\.lastPathComponent), ["A.gif", "b.QOI", "img1.PNG", "img2.png", "img10.png"])
        // New files show up on the next rescan, not before.
        try Data().write(to: dir.appendingPathComponent("img3.png"))
        XCTAssertTrue(library.refresh(at: 0))
        XCTAssertEqual(library.files.count, 6)
        try Data().write(to: dir.appendingPathComponent("img4.png"))
        XCTAssertFalse(library.refresh(at: 2))
        XCTAssertTrue(library.refresh(at: 6))
        XCTAssertEqual(MediaLibrary(directory: nil).files, [])
    }

    func testPlacement() {
        let screen = (w: 320, h: 240)
        XCTAssertEqual(MediaLoader.placement(w: 640, h: 480, in: screen, fit: .fit), Rect(0, 0, 320, 240))
        XCTAssertEqual(MediaLoader.placement(w: 100, h: 100, in: screen, fit: .fit), Rect(40, 0, 240, 240))
        XCTAssertEqual(MediaLoader.placement(w: 100, h: 100, in: screen, fit: .fill), Rect(0, -40, 320, 320))
        XCTAssertEqual(MediaLoader.placement(w: 1000, h: 250, in: screen, fit: .fill), Rect(-320, 0, 960, 240))
    }

    func testPrepareCropsFillsAndPosterises() {
        // A left-to-right grey ramp, 64x16.
        let ramp = Bitmap(width: 64, height: 16)
        for y in 0..<16 { for x in 0..<64 { ramp[x, y] = Color(r: UInt8(x * 4), g: UInt8(x * 4), b: UInt8(x * 4)) } }
        let filled = MediaLoader.prepare(frames: [ramp], delays: [0], name: "r", fit: .fill, theme: .neon)
        XCTAssertEqual(filled.frames[0].width, 320)
        XCTAssertEqual(filled.frames[0].height, 240)
        XCTAssertEqual(filled.origin, Point(0, 0))
        let fitted = MediaLoader.prepare(frames: [ramp], delays: [0], name: "r", fit: .fit, theme: .neon)
        XCTAssertEqual(fitted.frames[0].width, 320)
        XCTAssertEqual(fitted.frames[0].height, 80)
        XCTAssertEqual(fitted.origin, Point(0, 80))

        let holo = MediaLoader.prepare(frames: [ramp], delays: [0], name: "r", fit: .holo, theme: .amber)
        let palette = Set(Poster.palette(.amber).map { $0.packed | 0xFF })
        let shaded = Set(Poster.palette(.amber).map { $0.mixed(with: Theme.amber.background, 0.3).packed | 0xFF })
        let used = Set(holo.frames[0].pixels)
        XCTAssertTrue(used.isSubset(of: palette.union(shaded)))
        XCTAssertEqual(used.intersection(palette).count, Poster.levels, "a full ramp uses every band")
        // Bands rise left to right.
        let row = holo.frames[0].pixels[0..<320]
        let order = Poster.palette(.amber).map { $0.packed | 0xFF }
        let indices = row.compactMap { order.firstIndex(of: $0) }
        XCTAssertEqual(indices, indices.sorted())
    }

    func testLinkPacing() {
        let a = Bitmap(width: 64, height: 64, fill: Color(0x112233))
        XCTAssertEqual(MediaLoader.linkSlowdown(frames: [a, a.copy()], delays: [0.1, 0.1], budget: 30_000), 1)
        var rng = XRandom(seed: 3)
        let noisy = (0..<4).map { _ in
            Bitmap(width: 320, height: 240, pixels: (0..<(320 * 240)).map { _ in UInt32(truncatingIfNeeded: rng.next()) | 0xFF })
        }
        let slow = MediaLoader.linkSlowdown(frames: noisy, delays: [0.05, 0.05, 0.05, 0.05], budget: 30_000)
        // Four full noisy frames (~150 KB each) in 0.2 s need ~100x.
        XCTAssertGreaterThan(slow, 50)
        XCTAssertEqual(MediaLoader.updateCost(from: a, to: a), 0)
        XCTAssertEqual(MediaScreen.animationHold(3), 12)
        XCTAssertEqual(MediaScreen.animationHold(45), 30)
        XCTAssertEqual(MediaScreen.animationHold(0), 10)
    }

    func testGesturesAdvanceAndCycleTheLook() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glance-media-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let image = Bitmap(width: 8, height: 6, fill: Color(0x3366FF))
        for name in ["1.qoi", "2.qoi", "3.qoi"] { try image.qoiData().write(to: dir.appendingPathComponent(name)) }
        try Data("junk".utf8).write(to: dir.appendingPathComponent("4.png"))

        let settings = MemoryPageSettings()
        let screen = MediaScreen(directory: dir, settings: settings)
        screen.prefetch = false
        let ctx = RenderContext(time: 0)
        XCTAssertEqual(screen.currentFile?.lastPathComponent, "1.qoi")
        _ = screen.handle(.tap(Point(1, 1)), ctx)
        XCTAssertEqual(screen.currentFile?.lastPathComponent, "2.qoi")
        _ = screen.handle(.swipe(.down, from: Point(1, 1)), ctx)
        _ = screen.handle(.swipe(.down, from: Point(1, 1)), ctx)
        XCTAssertEqual(screen.currentFile?.lastPathComponent, "4.png", "wraps backwards")
        // A broken file shows an error card instead of crashing, then moves on.
        let canvas = Canvas(width: Display.width, height: Display.height)
        screen.draw(canvas, RenderContext(time: 1))
        screen.draw(canvas, RenderContext(time: 6))
        XCTAssertEqual(screen.currentFile?.lastPathComponent, "1.qoi")

        XCTAssertEqual(screen.fit, .fit)
        _ = screen.handle(.longPress(Point(1, 1)), ctx)
        XCTAssertEqual(screen.fit, .fill)
        XCTAssertEqual(settings.integer(MediaScreen.fitKey), MediaFit.fill.rawValue)
        XCTAssertEqual(MediaScreen(directory: dir, settings: settings).fit, .fill)

        // Stills advance on their own.
        screen.stillDuration = 5
        screen.draw(canvas, RenderContext(time: 3))
        XCTAssertEqual(screen.currentFile?.lastPathComponent, "1.qoi")
        screen.draw(canvas, RenderContext(time: 6))
        XCTAssertEqual(screen.currentFile?.lastPathComponent, "2.qoi")
    }
}
