import Foundation
import GlanceCore

/// Plays a stream of frames through the real `FrameEncoder` over a modelled
/// serial link with the session's flow control (one frame in flight, the
/// next one encoded when the ACK comes back, refinement when nothing new is
/// waiting), so tools and tests can say what a board would actually get:
/// frames per second, bytes, quality. The board decodes a frame while the
/// next packets are still arriving, so a frame's time on the link is its
/// bytes over the line rate plus a fixed turnaround.
public struct LinkSimulator {
    public struct Result: Sendable {
        /// Frames delivered, not counting refinements.
        public var frames = 0
        public var refinements = 0
        public var bytes = 0
        public var lossyBytes = 0
        public var seconds = 0.0
        /// Mean JPEG quality of frames that had JPEG in them.
        public var meanQuality = 0.0
        public var largestFrame = 0
        public var firstFrameBytes = 0
        /// Seconds from the first frame being rendered until it was on screen.
        public var firstFrameSeconds = 0.0
        /// What the board showed at the end.
        public var shown: [UInt16] = []
        public var stats = FrameEncoder.Stats()

        public var framesPerSecond: Double { seconds > 0 ? Double(frames) / seconds : 0 }
        public var bytesPerSecond: Double { seconds > 0 ? Double(bytes) / seconds : 0 }
    }

    public var bytesPerSecond: Double
    /// ACK round trip and per-frame overhead beyond the bytes themselves.
    public var turnaround = 0.004
    public var jpeg: Bool
    /// The board takes DEFLATE565 (firmware 0.4+); false models older firmware.
    public var deflate: Bool
    public var lossy = FrameEncoder.LossySettings()

    public init(bytesPerSecond: Double = Double(Wire.bytesPerSecond), jpeg: Bool = true, deflate: Bool = true) {
        self.bytesPerSecond = bytesPerSecond
        self.jpeg = jpeg
        self.deflate = deflate
    }

    /// Runs for `seconds`. `render(t)` is asked for a frame `fps` times a
    /// second and returns nil when nothing changed (as a deck does).
    public func run(seconds: Double, fps: Double, render: (Double) -> Bitmap?) -> Result {
        let encoder = FrameEncoder()
        encoder.allowJPEG = jpeg
        encoder.allowDeflate = deflate
        encoder.lossy = lossy
        let board = VirtualBoard(uid: [0, 0, 0, 0, 0, 0])
        board.supportsJPEG = jpeg
        board.supportsDeflate = deflate
        board.receive(Packet.hello(version: Wire.protocolVersion).encoded())
        var result = Result()
        var pending: Bitmap?
        var pendingAt = 0.0
        var nextRender = 0.0
        var linkFree = 0.0
        var seq: UInt16 = 0
        var qualitySum = 0.0, qualityFrames = 0
        var t = 0.0
        let step = 0.001
        while t < seconds {
            if t >= nextRender {
                if let b = render(t) {
                    if pending == nil { pendingAt = t }
                    pending = b
                }
                nextRender += 1 / fps
            }
            if t >= linkFree {
                var frame: EncodedFrame?
                if let b = pending {
                    seq &+= 1
                    let quality = encoder.lossy.quality
                    frame = encoder.encodeFrame(b, seq: seq, time: t)
                    pending = nil
                    if let f = frame {
                        if result.frames == 0 {
                            result.firstFrameBytes = f.bytes.count
                            result.firstFrameSeconds = t - pendingAt + Double(f.bytes.count) / bytesPerSecond + turnaround
                        }
                        result.frames += 1
                        if f.lossyBytes > 0 { qualitySum += Double(quality); qualityFrames += 1 }
                    }
                } else if jpeg {
                    seq &+= 1
                    frame = encoder.refinementFrame(seq: seq, time: t)
                    if frame != nil { result.refinements += 1 }
                }
                if let f = frame {
                    let duration = Double(f.bytes.count) / bytesPerSecond + turnaround
                    board.receive(f.bytes)
                    encoder.noteDelivered(f, seconds: duration)
                    result.bytes += f.bytes.count
                    result.lossyBytes += f.lossyBytes
                    result.largestFrame = max(result.largestFrame, f.bytes.count)
                    linkFree = t + duration
                }
            }
            t += step
        }
        result.seconds = seconds
        result.meanQuality = qualityFrames > 0 ? qualitySum / Double(qualityFrames) : 0
        result.shown = board.framebuffer
        result.stats = encoder.stats
        return result
    }
}
