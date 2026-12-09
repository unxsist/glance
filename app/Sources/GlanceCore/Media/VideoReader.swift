import Foundation

/// Frames of a video file, decoded and scaled by ffmpeg in a separate
/// process and read from its standard output as raw RGB. Reading is pull
/// driven: when nobody calls `next()`, the pipe fills and ffmpeg waits, so a
/// video nobody watches costs nothing but the paused process.
public final class VideoReader {
    public enum Failure: Error, Equatable {
        /// ffmpeg is not installed (or not where `ffmpegPath` looks).
        case noFFmpeg
    }

    /// How the picture is placed on the `width` x `height` frame.
    public enum Placement: Sendable {
        /// Whole picture, black bars.
        case fit
        /// Fills the frame, edges cropped.
        case fill
    }

    public struct Info: Sendable, Equatable {
        public var width: Int
        public var height: Int
        public var fps: Double
        /// Seconds, 0 when unknown (a stream).
        public var duration: Double
    }

    /// Extensions the media page plays as video.
    public static let extensions: Set<String> = ["mp4", "m4v", "mov", "mkv", "webm", "avi", "mpg", "mpeg", "ts"]

    public let width: Int
    public let height: Int
    /// Frames per second ffmpeg delivers (the source rate, at most `maxFPS`).
    public let fps: Double
    public let start: Double
    private let process: Process
    private let output: FileHandle
    private var frameIndex = 0
    private var finished = false

    /// `$GLANCE_FFMPEG`, else `ffmpeg` on the PATH or in the usual Homebrew
    /// places; on Windows `ffmpeg.exe` on the PATH or where winget links it.
    public static func ffmpegPath(environment env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        #if os(Windows)
        if let p = env["GLANCE_FFMPEG"], FileManager.default.fileExists(atPath: p) { return p }
        let path = env.first { $0.key.uppercased() == "PATH" }?.value ?? ""
        var dirs = path.split(separator: ";").map(String.init)
        if let local = env["LOCALAPPDATA"], !local.isEmpty { dirs.append(local + "\\Microsoft\\WinGet\\Links") }
        return dirs.map { ($0.hasSuffix("\\") ? $0 : $0 + "\\") + "ffmpeg.exe" }.first { FileManager.default.fileExists(atPath: $0) }
        #else
        if let p = env["GLANCE_FFMPEG"], FileManager.default.isExecutableFile(atPath: p) { return p }
        let dirs = (env["PATH"] ?? "").split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
        return dirs.map { $0 + "/ffmpeg" }.first { FileManager.default.isExecutableFile(atPath: $0) }
        #endif
    }

    /// Size, frame rate and length of the first video stream, read from
    /// ffmpeg's description of the file.
    public static func probe(_ url: URL) -> Info? {
        guard let ffmpeg = ffmpegPath() else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg)
        p.arguments = ["-hide_banner", "-i", url.path]
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let text = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return parseProbe(text)
    }

    /// Parses `ffmpeg -i` output: `Duration: 00:00:05.00` and the first
    /// `Video:` line's `WxH` and `N fps`.
    static func parseProbe(_ text: String) -> Info? {
        var duration = 0.0
        if let r = text.range(of: "Duration: ") {
            let parts = text[r.upperBound...].prefix(11).split(separator: ":")
            if parts.count == 3, let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]) {
                duration = h * 3600 + m * 60 + s
            }
        }
        guard let line = text.split(separator: "\n").first(where: { $0.contains("Video:") }) else { return nil }
        var size: (Int, Int)?
        for word in line.split(whereSeparator: { $0 == " " || $0 == "," }) {
            let dims = word.split(separator: "x")
            if dims.count == 2, let w = Int(dims[0]), let h = Int(dims[1]), w > 0, h > 0 { size = (w, h); break }
        }
        var fps = 25.0
        let tokens = line.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        if let i = tokens.firstIndex(of: "fps"), i > 0, let v = Double(tokens[i - 1]), v > 0 { fps = v }
        else if let i = tokens.firstIndex(of: "tbr"), i > 0, let v = Double(tokens[i - 1].replacingOccurrences(of: "k", with: "000")), v > 0 { fps = v }
        guard let size else { return nil }
        return Info(width: size.0, height: size.1, fps: fps, duration: duration)
    }

    /// Starts ffmpeg on `url` (a file, or "-" for standard input) at
    /// `start` seconds, delivering `width` x `height` frames at the source
    /// rate capped to `maxFPS`.
    public init(url: URL, width: Int = Display.width, height: Int = Display.height, placement: Placement = .fit,
                start: Double = 0, sourceFPS: Double, maxFPS: Double = 30, loop: Bool = false) throws {
        guard let ffmpeg = VideoReader.ffmpegPath() else { throw VideoReader.Failure.noFFmpeg }
        self.width = width
        self.height = height
        self.start = start
        fps = min(maxFPS, max(1, sourceFPS))
        let scale: String
        switch placement {
        case .fit:
            scale = "scale=\(width):\(height):force_original_aspect_ratio=decrease:flags=area,pad=\(width):\(height):(ow-iw)/2:(oh-ih)/2:black"
        case .fill:
            scale = "scale=\(width):\(height):force_original_aspect_ratio=increase:flags=area,crop=\(width):\(height)"
        }
        var args = ["-hide_banner", "-loglevel", "error", "-nostdin"]
        if loop { args += ["-stream_loop", "-1"] }
        if start > 0 { args += ["-ss", String(format: "%.3f", start)] }
        args += ["-i", url.path == "/dev/stdin" ? "-" : url.path, "-an", "-sn",
                 "-vf", "fps=\(String(format: "%.3f", fps)),\(scale)", "-pix_fmt", "rgb24", "-f", "rawvideo", "-"]
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        if url.path == "/dev/stdin" { p.standardInput = FileHandle.standardInput } else { p.standardInput = FileHandle.nullDevice }
        try p.run()
        process = p
        output = out.fileHandleForReading
    }

    deinit { stop() }

    /// Seconds into the video of the frame `next()` returns next.
    public var position: Double { start + Double(frameIndex) / fps }
    public var isFinished: Bool { finished }

    /// The next frame as packed RGB (3 bytes a pixel, row by row), or nil at
    /// the end. Blocks until ffmpeg delivers it.
    public func nextRGB() -> Data? {
        guard !finished else { return nil }
        let size = width * height * 3
        var data = Data()
        data.reserveCapacity(size)
        while data.count < size {
            let chunk = output.readData(ofLength: size - data.count)
            if chunk.isEmpty {
                finished = true
                return nil
            }
            data.append(chunk)
        }
        frameIndex += 1
        return data
    }

    /// The next frame, or nil at the end. Blocks until ffmpeg delivers it.
    public func next() -> Bitmap? {
        guard let data = nextRGB() else { return nil }
        return VideoReader.bitmap(rgb: data, width: width, height: height)
    }

    /// Packed RGB to a bitmap.
    public static func bitmap(rgb data: Data, width: Int, height: Int) -> Bitmap {
        var px = [UInt32](repeating: 0xFF, count: width * height)
        data.withUnsafeBytes { raw in
            let b = raw.bindMemory(to: UInt8.self)
            for i in 0..<(width * height) {
                px[i] = UInt32(b[3 * i]) << 24 | UInt32(b[3 * i + 1]) << 16 | UInt32(b[3 * i + 2]) << 8 | 0xFF
            }
        }
        return Bitmap(width: width, height: height, pixels: px)
    }

    /// Ends ffmpeg. Safe to call more than once.
    public func stop() {
        guard !finished || process.isRunning else { return }
        finished = true
        if process.isRunning { process.terminate() }
        try? output.close()
    }
}
