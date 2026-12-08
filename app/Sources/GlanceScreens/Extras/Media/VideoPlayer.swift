import Foundation
import GlanceCore
import GlanceControl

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
    /// Size frames are scaled to (a board, or a whole wall of boards).
    public let width: Int
    public let height: Int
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

    public init?(url: URL, placement: VideoReader.Placement = .fit, maxFPS: Double = 15,
                 width: Int = Display.width, height: Int = Display.height) {
        guard let info = VideoReader.probe(url) else { return nil }
        self.url = url
        self.info = info
        self.placement = placement
        self.maxFPS = maxFPS
        self.width = width
        self.height = height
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
        guard let r = try? VideoReader(url: url, width: width, height: height, placement: placement, start: within, sourceFPS: info.fps, maxFPS: maxFPS, loop: duration > 0) else {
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
