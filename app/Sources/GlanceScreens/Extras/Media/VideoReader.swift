import Foundation
import GlanceCore

/// Frames of a video file, decoded and scaled by ffmpeg in a separate
/// process and read from its standard output as raw RGB. Reading is pull
/// driven: when nobody calls `next()`, the pipe fills and ffmpeg waits, so a
/// video nobody watches costs nothing but the paused process.
public final class VideoReader {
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

    /// `$GLANCE_FFMPEG`, else `ffmpeg` on the PATH or in the usual Homebrew places.
    public static func ffmpegPath() -> String? {
        let env = ProcessInfo.processInfo.environment
        if let p = env["GLANCE_FFMPEG"], FileManager.default.isExecutableFile(atPath: p) { return p }
        let dirs = (env["PATH"] ?? "").split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
        return dirs.map { $0 + "/ffmpeg" }.first { FileManager.default.isExecutableFile(atPath: $0) }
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
        guard let ffmpeg = VideoReader.ffmpegPath() else { throw MediaError.unsupported("video (ffmpeg not found)") }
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

    /// The next frame, or nil at the end. Blocks until ffmpeg delivers it.
    public func next() -> Bitmap? {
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

extension VideoReader {
    /// Decodes one still picture (any format ffmpeg reads) to a bitmap, or
    /// nil without ffmpeg. Pictures larger than 1920 px are scaled down.
    public static func still(_ data: Data) -> Bitmap? {
        guard let ffmpeg = ffmpegPath() else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg)
        p.arguments = ["-hide_banner", "-loglevel", "error", "-i", "-", "-frames:v", "1",
                       "-vf", "scale='min(1920,iw)':-2", "-f", "image2pipe", "-vcodec", "png", "-"]
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        // Feed the input on another thread so a full output pipe cannot deadlock.
        let writer = input.fileHandleForWriting
        DispatchQueue.global(qos: .utility).async {
            try? writer.write(contentsOf: data)
            try? writer.close()
        }
        let png = output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        return try? Bitmap(png: png)
    }
}

/// Plays a video file for a page: a background thread keeps a few frames
/// decoded ahead, and the page asks for the frame belonging to its playback
/// time. When the page stops asking (swiped away), the buffer fills, the
/// thread waits and ffmpeg pauses; after `idleTimeout` seconds unasked the
/// player shuts ffmpeg down, and the next request restarts it where it was.
public final class VideoPlayer {
    public let url: URL
    public let info: VideoReader.Info
    public let placement: VideoReader.Placement
    public let maxFPS: Double
    /// Seconds without a `frame(at:)` call before ffmpeg is stopped.
    public var idleTimeout = 20.0

    private let lock = NSLock()
    private let space = DispatchSemaphore(value: 3)
    private var buffer: [(time: Double, bitmap: Bitmap)] = []
    private var reader: VideoReader?
    private var generation = 0
    private var lastAsked = 0.0
    private var current: (time: Double, bitmap: Bitmap)?
    private var ended = false

    public init?(url: URL, placement: VideoReader.Placement = .fit, maxFPS: Double = 15) {
        guard let info = VideoReader.probe(url) else { return nil }
        self.url = url
        self.info = info
        self.placement = placement
        self.maxFPS = maxFPS
    }

    deinit { stop() }

    /// Frames per second the page should redraw at.
    public var fps: Double { min(maxFPS, info.fps) }
    /// True while ffmpeg is running (for tests and status).
    public var isRunning: Bool { lock.withLock { reader != nil } }

    /// The newest frame due at `time` seconds of playback (the video loops),
    /// or the last one shown while the next is not decoded yet.
    public func frame(at time: Double) -> Bitmap? {
        let t = max(0, time)
        lock.lock()
        lastAsked = ProcessInfo.processInfo.systemUptime
        // No reader, a jump back, or far behind: start afresh at `t`.
        let behind = buffer.isEmpty && (current.map { t - $0.time > 2 } ?? false)
        if reader == nil || (current.map { t + 0.5 < $0.time } ?? false) || behind || (ended && buffer.isEmpty) {
            lock.unlock()
            start(at: t)
            lock.lock()
        }
        while let first = buffer.first, first.time <= t + 0.5 / fps {
            current = first
            buffer.removeFirst()
            space.signal()
        }
        let shown = current?.bitmap
        lock.unlock()
        return shown
    }

    /// Stops ffmpeg; the next `frame(at:)` starts it again.
    public func stop() {
        lock.lock()
        let r = reader
        reader = nil
        generation += 1
        let waiting = buffer.count
        buffer.removeAll()
        lock.unlock()
        r?.stop()
        for _ in 0..<waiting { space.signal() }
    }

    private func start(at time: Double) {
        stop()
        // ffmpeg seeks within one loop; frame times stay on the caller's clock.
        let duration = info.duration
        let within = duration > 0 ? time.truncatingRemainder(dividingBy: duration) : time
        let base = time - within
        guard let r = try? VideoReader(url: url, placement: placement, start: within, sourceFPS: info.fps, maxFPS: maxFPS, loop: duration > 0) else {
            return
        }
        lock.lock()
        reader = r
        ended = false
        current = nil
        let gen = generation
        lastAsked = ProcessInfo.processInfo.systemUptime
        lock.unlock()
        Thread.detachNewThread { [weak self] in
            while true {
                guard let self else { r.stop(); return }
                // Wait for room; wake now and then to notice an idle page.
                if self.space.wait(timeout: .now() + 1) == .timedOut {
                    let idle = self.lock.withLock { ProcessInfo.processInfo.systemUptime - self.lastAsked > self.idleTimeout && self.generation == gen }
                    if idle { self.stop() }
                    if self.lock.withLock({ self.generation != gen }) { return }
                    continue
                }
                let pts = r.position
                guard let bitmap = r.next() else {
                    self.lock.withLock { if self.generation == gen { self.ended = true } }
                    self.space.signal()
                    return
                }
                bitmap.photoRegions = [Rect(0, 0, bitmap.width, bitmap.height)]
                let keep = self.lock.withLock { () -> Bool in
                    guard self.generation == gen else { return false }
                    self.buffer.append((base + pts, bitmap))
                    return true
                }
                if !keep { self.space.signal(); return }
            }
        }
    }
}
