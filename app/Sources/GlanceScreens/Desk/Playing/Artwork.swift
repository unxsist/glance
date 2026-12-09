import Foundation
import GlanceCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#elseif os(Windows)
import WinSDK
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Cover art: fetched from whatever URL the player gives (`file://`,
/// `http(s)://`, `data:`), decoded, cropped square, and drawn either in
/// full colour or as a duotone in the theme's colours.
public enum Artwork {
    /// Side of the square kept in memory; the page shows it at about 108 px.
    public static let size = 128
    /// Covers larger than this are not fetched.
    static let maxBytes = 8 << 20

    /// Loads and decodes a cover, or nil.
    public static func load(_ url: String, runner: HostRunner = HostProcess()) async -> Bitmap? {
        guard let data = await fetch(url) else { return nil }
        guard let image = await decode(data, runner: runner) else { return nil }
        return square(image, side: size)
    }

    /// Covers larger than this many pixels are not decoded or converted.
    static let maxPixels = 4096 * 4096

    /// The URL comes from whichever program says it is playing (any process
    /// on the session bus, or a web page through the browser's media
    /// controls), so: regular files only, a size cap that holds while
    /// downloading, a time limit for the whole download, and no requests to
    /// this machine or the local network.
    static func fetch(_ url: String) async -> Data? {
        if url.hasPrefix("data:") {
            guard url.utf8.count <= maxBytes * 2, let comma = url.firstIndex(of: ",") else { return nil }
            let header = url[..<comma], payload = String(url[url.index(after: comma)...])
            if header.hasSuffix(";base64") { return Data(base64Encoded: payload, options: .ignoreUnknownCharacters) }
            return payload.removingPercentEncoding.map { Data($0.utf8) }
        }
        guard let u = URL(string: url) else { return nil }
        if u.isFileURL { return readRegularFile(u.path, maxBytes: maxBytes) }
        guard mayFetch(u) else { return nil }
        return await download(u, maxBytes: maxBytes, timeout: 10)
    }

    /// A regular file's bytes, or nil for anything else (devices, FIFOs,
    /// sockets) and for files over `maxBytes`.
    static func readRegularFile(_ path: String, maxBytes: Int) -> Data? {
        #if os(Windows)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.intValue <= maxBytes,
              let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes + 1), data.count <= maxBytes else { return nil }
        return data
        #else
        let fd = open(path, O_RDONLY | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, Int(info.st_size) <= maxBytes else { return nil }
        guard let data = try? handle.read(upToCount: maxBytes + 1), data.count <= maxBytes else { return nil }
        return data
        #endif
    }

    /// Whether a cover URL may be fetched: http(s) to a name or a public
    /// address. Loopback, private, link-local (cloud metadata) and
    /// unspecified addresses are refused, and so is `localhost`.
    static func mayFetch(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var host = url.host?.lowercased(), !host.isEmpty else { return false }
        if host.hasPrefix("[") { host = String(host.dropFirst().dropLast()) }
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") { return false }
        var v4 = in_addr()
        if inet_pton(AF_INET, host, &v4) == 1 {
            let a = [UInt8](withUnsafeBytes(of: v4) { Array($0) })
            switch (a[0], a[1]) {
            case (0, _), (10, _), (127, _), (169, 254), (192, 168), (100, 64...127): return false
            case (172, 16...31): return false
            default: return a[0] < 224
            }
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, host, &v6) == 1 {
            let a = [UInt8](withUnsafeBytes(of: v6) { Array($0) })
            if a.allSatisfy({ $0 == 0 }) || a[0..<15].allSatisfy({ $0 == 0 }) { return false }  // :: and ::1
            if a[0] & 0xFE == 0xFC || (a[0] == 0xFE && a[1] & 0xC0 == 0x80) || a[0] == 0xFF { return false }  // ULA, link-local, multicast
            if a[0..<10].allSatisfy({ $0 == 0 }), a[10] == 0xFF, a[11] == 0xFF { return false }  // v4-mapped: refuse rather than decode
            return true
        }
        // Other numeric forms (`2130706433`, `0x7f.1`) that some resolvers accept.
        if host.allSatisfy({ $0.isNumber || $0 == "." || $0 == "x" }) { return false }
        return true
    }

    /// Downloads at most `maxBytes` within `timeout` seconds in all, without
    /// following redirects to places `mayFetch` refuses. Nil on any failure.
    static func download(_ url: URL, maxBytes: Int, timeout: TimeInterval) async -> Data? {
        let delegate = CappedDownload(maxBytes: maxBytes)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = min(6, timeout)
        config.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        var request = URLRequest(url: url, timeoutInterval: min(6, timeout))
        request.setValue("Glance", forHTTPHeaderField: "User-Agent")
        let task = session.dataTask(with: request)
        // Both return at once. invalidateAndCancel() would not: outside Apple
        // systems it waits for the session's queue, which a cancelled
        // transfer can keep busy for seconds (over a minute on Windows),
        // holding the answer back and a thread of the task pool with it.
        defer {
            task.cancel()
            session.finishTasksAndInvalidate()
        }
        // The time limit is kept here, not left to URLSession: on Linux a
        // cancelled or endless transfer can report its end long after it.
        let watchdog = Task {
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            if !Task.isCancelled { delegate.complete(nil); task.cancel() }
        }
        defer { watchdog.cancel() }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
            delegate.onFinish { continuation.resume(returning: $0) }
            task.resume()
        }
    }

    final class CappedDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let maxBytes: Int
        var data = Data()
        var failed = false
        var finish: ((Data?) -> Void)?
        private let lock = NSLock()
        init(maxBytes: Int) { self.maxBytes = maxBytes }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            let ok = (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
            let declared = response.expectedContentLength
            if !ok || declared > Int64(maxBytes) {
                lock.lock(); failed = true; lock.unlock()
                completionHandler(.cancel)
                return
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
            lock.lock()
            data.append(chunk)
            let over = data.count > maxBytes
            if over { failed = true; data = Data() }
            lock.unlock()
            // Answer at the cap; the cancelled task's own end may come much later.
            if over { complete(nil); dataTask.cancel() }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(request.url.map(Artwork.mayFetch) == true ? request : nil)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            lock.lock()
            let result: Data? = (error == nil && !failed) ? data : nil
            lock.unlock()
            complete(result)
        }

        func onFinish(_ handler: @escaping (Data?) -> Void) {
            lock.lock(); finish = handler; lock.unlock()
        }

        /// Hands the result over once; later calls do nothing.
        func complete(_ result: Data?) {
            lock.lock()
            let done = finish
            finish = nil
            lock.unlock()
            done?(result)
        }
    }

    enum Format: String { case png, jpeg = "jpg", gif, qoi, webp }

    static func sniff(_ data: Data) -> Format? {
        let b = [UInt8](data.prefix(12))
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return .png }
        if b.starts(with: [0xFF, 0xD8, 0xFF]) { return .jpeg }
        if b.starts(with: [0x47, 0x49, 0x46, 0x38]) { return .gif }
        if b.starts(with: [0x71, 0x6F, 0x69, 0x66]) { return .qoi }
        if b.count >= 12, b[0...3] == [0x52, 0x49, 0x46, 0x46], b[8...11] == [0x57, 0x45, 0x42, 0x50] { return .webp }
        return nil
    }

    /// PNG, GIF and QOI are decoded here; JPEG and WebP by the host's
    /// decoder when one is registered (the Mac app registers ImageIO),
    /// else, on Linux, by `djpeg`, `magick` or `ffmpeg` if installed.
    static func decode(_ data: Data, runner: HostRunner) async -> Bitmap? {
        guard let format = sniff(data) else { return nil }
        // A JPEG's size is in its header: refuse a bomb before any decoder
        // (ours, or djpeg writing gigabytes of PPM) sees it.
        if format == .jpeg, let size = JPEGDecoder.declaredSize([UInt8](data.prefix(256 << 10))), size.width * size.height > maxPixels { return nil }
        if let decoded = try? MediaLoader.decode(data, ext: format.rawValue), let first = decoded.frames.first { return first }
        return await convert(data, format: format, runner: runner)
    }

    /// Converts through a command-line tool into PNG or PPM, which are read here.
    static func convert(_ data: Data, format: Format, runner: HostRunner) async -> Bitmap? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glance-art-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let input = dir.appendingPathComponent("in.\(format.rawValue)")
        guard (try? data.write(to: input)) != nil else { return nil }
        let png = dir.appendingPathComponent("out.png"), ppm = dir.appendingPathComponent("out.ppm")
        var attempts: [(HostCommand, URL)] = []
        if format == .jpeg { attempts.append((HostCommand("djpeg", ["-pnm", "-outfile", ppm.path, input.path]), ppm)) }
        attempts.append((HostCommand("magick", [input.path, "-resize", "256x256>", png.path]), png))
        attempts.append((HostCommand("ffmpeg", ["-loglevel", "error", "-y", "-i", input.path, "-vf", "scale='min(256,iw)':-1", png.path]), png))
        for (command, output) in attempts where HostSearchPath.find(command.executable) != nil {
            let r = await runner.run(command, timeout: 8)
            guard r.succeeded, let bytes = try? Data(contentsOf: output) else { continue }
            if output == ppm, let image = ppmImage(bytes) { return image }
            if output == png, let image = try? Bitmap(png: bytes) { return image }
        }
        return nil
    }

    /// Binary PPM (P6, 8-bit), as `djpeg -pnm` writes it. Greyscale JPEGs
    /// come out as PGM (P5).
    static func ppmImage(_ data: Data) -> Bitmap? {
        let bytes = [UInt8](data)
        var i = 0
        func token() -> Int? {
            while i < bytes.count {
                if bytes[i] == UInt8(ascii: "#") {
                    while i < bytes.count, bytes[i] != 0x0A { i += 1 }
                } else if bytes[i] == 0x20 || bytes[i] == 0x0A || bytes[i] == 0x0D || bytes[i] == 0x09 {
                    i += 1
                } else { break }
            }
            var n = 0, digits = 0
            while i < bytes.count, bytes[i] >= 0x30, bytes[i] <= 0x39 {
                n = n * 10 + Int(bytes[i] - 0x30)
                i += 1
                digits += 1
            }
            return digits > 0 ? n : nil
        }
        guard bytes.count > 2, bytes[0] == UInt8(ascii: "P"), bytes[1] == UInt8(ascii: "6") || bytes[1] == UInt8(ascii: "5") else { return nil }
        let channels = bytes[1] == UInt8(ascii: "6") ? 3 : 1
        i = 2
        guard let w = token(), let h = token(), let maxValue = token(), w > 0, h > 0, maxValue == 255 else { return nil }
        i += 1  // the single whitespace after the header
        guard bytes.count - i >= w * h * channels else { return nil }
        var pixels = [UInt32](repeating: 0, count: w * h)
        for p in 0..<(w * h) {
            let o = i + p * channels
            let r = UInt32(bytes[o]), g = UInt32(bytes[o + (channels == 3 ? 1 : 0)]), b = UInt32(bytes[o + (channels == 3 ? 2 : 0)])
            pixels[p] = r << 24 | g << 16 | b << 8 | 0xFF
        }
        return Bitmap(width: w, height: h, pixels: pixels)
    }

    /// Centre crop to a square, scaled to `side`.
    public static func square(_ image: Bitmap, side: Int) -> Bitmap {
        let s = min(image.width, image.height)
        let cropped = image.width == image.height ? image : image.cropped(Rect((image.width - s) / 2, (image.height - s) / 2, s, s))
        return cropped.width == side ? cropped : cropped.scaled(width: side, height: side)
    }

    // MARK: Looks

    /// The duotone treatment: luminance cut into bands at quantiles (so a
    /// dark cover still spans the whole ramp), each a flat colour from deep
    /// `accent2` shadows to `accent` highlights, median-filtered for long
    /// runs and given the holo scanline. Costs a fraction of full colour on
    /// the link and sits in the HUD as if it were painted for it.
    public static func duotone(_ image: Bitmap, theme: Theme, dimmed: Bool = false) -> Bitmap {
        let w = image.width, h = image.height
        let lumas = image.pixels.map { UInt8(Poster.luma($0)) }
        let cuts = Poster.thresholds(lumas)
        var bands = lumas.map { l -> UInt8 in
            var b = 0
            while b < cuts.count, Int(l) >= cuts[b] { b += 1 }
            return UInt8(b)
        }
        bands = Poster.median3(bands, w: w, h: h)
        var colors = ramp(theme)
        if dimmed { colors = colors.map { $0.mixed(with: theme.background, 0.55) } }
        let packed = colors.map { $0.packed | 0xFF }
        let shade = colors.map { $0.mixed(with: theme.background, 0.28).packed | 0xFF }
        let out = Bitmap(width: w, height: h)
        for y in 0..<h {
            let scan = y % 3 == 2
            for x in 0..<w {
                let i = y * w + x
                out.pixels[i] = scan ? shade[Int(bands[i])] : packed[Int(bands[i])]
            }
        }
        return out
    }

    /// Five bands, dark to light.
    static func ramp(_ theme: Theme) -> [Color] {
        [
            theme.background.mixed(with: theme.accent2, 0.12),
            theme.background.mixed(with: theme.accent2, 0.42),
            theme.accent2.mixed(with: theme.accent, 0.45).mixed(with: theme.background, 0.25),
            theme.accent,
            theme.accent.mixed(with: .white, 0.65),
        ]
    }

    /// Full colour, slightly darkened when paused so the page reads as idle.
    public static func color(_ image: Bitmap, theme: Theme, dimmed: Bool) -> Bitmap {
        guard dimmed else { return image }
        let out = image.copy()
        for i in 0..<out.pixels.count {
            out.pixels[i] = Color(packed: out.pixels[i]).mixed(with: theme.background, 0.5).packed | 0xFF
        }
        return out
    }
}
