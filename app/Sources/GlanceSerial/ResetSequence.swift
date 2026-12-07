import Foundation
import GlanceCore

/// A byte link that can also drive the board's reset circuit and change
/// speed: what the flasher needs. `SerialPort` is the real one; tests use
/// pseudo-terminals and fakes.
public protocol ESPLink: ByteTransport {
    var baudRate: Int { get }
    func setBaudRate(_ rate: Int) throws
    /// Sets both lines in one operation. `true` = asserted (pin low).
    func setModemLines(dtr: Bool, rts: Bool) throws
    /// Drops received bytes not yet read from the driver.
    func discardInput()
}

/// DTR/RTS pulse trains for boards wired with the classic ESP32 auto-reset
/// circuit (ESP32-2432S024 and most dev boards with a CH340 or CP210x).
///
/// The circuit is two cross-coupled NPN transistors:
///
/// | DTR      | RTS      | EN (reset) | GPIO0 (boot) |
/// |----------|----------|------------|--------------|
/// | released | released | high (run) | high         |
/// | asserted | asserted | high (run) | high         |
/// | released | asserted | **low**    | high         |
/// | asserted | released | high       | **low**      |
///
/// So the chip is only held in reset while RTS alone is asserted, and only
/// sees GPIO0 low while DTR alone is asserted. Every step here writes both
/// lines in one ioctl (esptool's "UnixTightReset"), so no step passes through
/// an unintended combination. Timings follow esptool 5.
public struct ResetSequence: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        case lines(ModemLines)
        case wait(milliseconds: Int)
    }

    public var name: String
    public var steps: [Step]

    public init(name: String, steps: [Step]) {
        self.name = name
        self.steps = steps
    }

    /// Restart the chip into the firmware in flash (esptool `--after hard-reset`):
    /// hold EN low for 100 ms with GPIO0 high, then release both.
    public static let runFirmware = ResetSequence(name: "hard reset", steps: [
        .lines(ModemLines(dtr: false, rts: true)),
        .wait(milliseconds: 100),
        .lines(.idle),
    ])

    /// Restart the chip into the ROM serial bootloader (esptool
    /// `--before default-reset` on Unix): GPIO0 is held low while EN rises,
    /// then released 50 ms later once the ROM has sampled it.
    public static func bootloader(holdMilliseconds: Int = 100, releaseMilliseconds: Int = 50) -> ResetSequence {
        ResetSequence(name: "bootloader reset", steps: [
            .lines(.idle),
            .lines(ModemLines(dtr: true, rts: true)),
            .lines(ModemLines(dtr: false, rts: true)),   // EN low, GPIO0 high: in reset
            .wait(milliseconds: holdMilliseconds),
            .lines(ModemLines(dtr: true, rts: false)),   // EN high, GPIO0 low: boots the ROM loader
            .wait(milliseconds: releaseMilliseconds),
            .lines(.idle),                               // GPIO0 back high
        ])
    }

    /// Same as `bootloader()` with a longer hold, which esptool tries on
    /// alternate attempts for boards with a slow EN capacitor.
    public static let bootloaderSlow = bootloader(holdMilliseconds: 100, releaseMilliseconds: 550)

    /// Runs the steps on `link`, sleeping on the calling thread. Do not call
    /// from the main thread.
    public func run(on link: ESPLink) throws {
        for step in steps {
            switch step {
            case let .lines(lines): try link.setModemLines(dtr: lines.dtr, rts: lines.rts)
            case let .wait(ms): Thread.sleep(forTimeInterval: Double(ms) / 1000)
            }
        }
    }
}

extension SerialPort {
    /// Restarts the board into its firmware (EN pulse). Blocks ~100 ms.
    public func resetToFirmware() throws { try ResetSequence.runFirmware.run(on: self) }

    /// Restarts the board into the ROM serial bootloader. Blocks ~150 ms.
    public func resetToBootloader() throws { try ResetSequence.bootloader().run(on: self) }
}
