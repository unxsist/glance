import Foundation
import GlanceSerial
#if os(Windows)
import GlanceProtocol
#endif

/// A running flash job. Cancel stops it at the next packet; the board then
/// stays in its bootloader until it is flashed again or reset.
public final class FlashJob: @unchecked Sendable {
    public let port: String
    private let lock = NSLock()
    private var flasher: ESP32Flasher?
    private var cancelled = false

    init(port: String) { self.port = port }

    public func cancel() {
        lock.lock()
        cancelled = true
        let f = flasher
        lock.unlock()
        f?.cancel()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func attach(_ f: ESP32Flasher) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        flasher = f
        return !cancelled
    }
}

extension GlanceEngine {
    /// Writes a firmware image to the board on `port` (e.g. the merged
    /// `docs/flash/glance-esp32-2432s024.bin`, written at offset 0). The
    /// board's session on that port is closed first and reopened when the
    /// job ends. Progress and the result arrive on `callbackQueue`; the job
    /// also shows in `flashStatus` and as `.flash` changes.
    @discardableResult
    public func flash(port: String, image: URL, offset: UInt32 = 0, options flashOptions: ESP32Flasher.Options = ESP32Flasher.Options(),
                      callbackQueue: DispatchQueue = .main,
                      progress: ((FlashProgress) -> Void)? = nil,
                      log flashLog: ((String) -> Void)? = nil,
                      completion: ((Result<ChipInfo, Error>) -> Void)? = nil) -> FlashJob {
        let job = FlashJob(port: port)
        let imageData: Data
        do {
            imageData = try Data(contentsOf: image)
        } catch {
            callbackQueue.async { completion?(.failure(FlashError.serial("cannot read \(image.path): \(error.localizedDescription)"))) }
            return job
        }
        sync { flashBegan(port, image: image.lastPathComponent) }
        log("flashing \(image.lastPathComponent) (\(imageData.count) bytes) to \(port)")
        let thread = Thread { [self] in
            let result = GlanceEngine.runFlash(job: job, port: port, data: imageData, offset: offset, options: flashOptions,
                                               progress: { p in
                                                   self.queue.async { self.flashProgressed(port, p) }
                                                   if let progress { callbackQueue.async { progress(p) } }
                                               }, log: { line in
                                                   self.log("flash \(port): \(line)")
                                                   if let flashLog { callbackQueue.async { flashLog(line) } }
                                               })
            let phase: FlashStatus.Phase
            switch result {
            case .success(let chip): phase = .done(chip: chip.description)
            case .failure(FlashError.cancelled): phase = .cancelled
            case .failure(let e): phase = .failed("\(e)")
            }
            self.log("flash \(port): \(phase)")
            self.queue.async { self.flashEnded(port, phase) }
            callbackQueue.async { completion?(result) }
        }
        thread.name = "glance.flash"
        thread.start()
        return job
    }

    #if os(Windows)
    /// REBOOT mode 1, a full chip reset, as it travels; the leading 0x00
    /// ends whatever the firmware's reader held.
    static let downloadModeRequest: [UInt8] = [0] + Packet.unknown(type: MessageType.reboot, payload: [1]).encoded()
    #endif

    private static func runFlash(job: FlashJob, port: String, data: Data, offset: UInt32, options: ESP32Flasher.Options,
                                 progress: @escaping (FlashProgress) -> Void, log: @escaping (String) -> Void) -> Result<ChipInfo, Error> {
        // The session's port may take a moment to let go (it drains first).
        var serial: SerialPort?
        var lastError: Error?
        for _ in 0..<20 {
            if job.isCancelled { return .failure(FlashError.cancelled) }
            do {
                serial = try SerialPort(path: port, options: .init(baudRate: options.connectBaudRate))
                break
            } catch {
                lastError = error
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
        guard let serial else { return .failure(FlashError.serial("\(lastError.map { "\($0)" } ?? "cannot open \(port)")")) }
        defer { serial.close() }
        #if os(Windows)
        // Windows cannot switch DTR and RTS together, so the reset lines
        // alone rarely reach the loader; Glance firmware restarts into it
        // when asked (docs/serial.md, "Download mode from Windows").
        var options = options
        if options.downloadRequest == nil { options.downloadRequest = GlanceEngine.downloadModeRequest }
        #endif
        let flasher = ESP32Flasher(link: serial, options: options)
        flasher.onProgress = progress
        flasher.onLog = log
        defer { flasher.finish() }
        guard job.attach(flasher) else { return .failure(FlashError.cancelled) }
        do {
            return .success(try flasher.flash([ESP32Flasher.Region(offset: offset, data: data)]))
        } catch {
            return .failure(error)
        }
    }
}
