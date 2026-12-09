import Foundation
import GlanceCore

/// What a 3D printer is doing, in the shape every printer back end maps to
/// (Bambu Lab today; Klipper, OctoPrint and PrusaLink can fill the same
/// fields). The printer page draws nothing but this.
public struct PrinterStatus: Equatable, Sendable {
    /// The job's state, as the printer reports it.
    public enum Phase: String, Sendable, CaseIterable {
        /// Nothing known yet, or a state this version has no name for.
        case unknown
        case idle
        /// Before the first layer: heating, levelling, cleaning the nozzle.
        case preparing
        case printing
        case paused
        case finished
        case failed
        /// Stopped by the user: over, but nothing is wrong.
        case cancelled
    }

    /// Whether Glance can hear the printer at all.
    public enum Link: Equatable, Sendable {
        /// The first connection is being made.
        case connecting
        /// Reports are arriving.
        case online
        /// Connected and subscribed, but the printer sends nothing.
        case silent
        case offline(LinkFault)
    }

    /// Why a printer is offline, so the page can say what to do about it.
    public enum LinkFault: Equatable, Sendable {
        /// No answer at its address (off, asleep, another network).
        case unreachable
        /// The printer refused the access code.
        case accessDenied
        /// The printer's certificate is not the one remembered at setup.
        case certificateChanged
        /// Anything else, in a few words.
        case other(String)
    }

    /// A heater: where it is and where it is going. No target means off.
    public struct Heat: Equatable, Sendable {
        public var current: Double
        public var target: Double?

        public init(_ current: Double, target: Double? = nil) {
            self.current = current
            // Printers send "off" as a target of zero.
            self.target = target.flatMap { $0 > 0 ? $0 : nil }
        }

        /// Heating towards a target it has not reached yet.
        public var isHeating: Bool {
            guard let target else { return false }
            return current < target - 3
        }
    }

    /// One filament position: a slot of a material unit, or the spool
    /// holder on the back.
    public struct Slot: Equatable, Sendable {
        /// Which unit it belongs to: 0, 1, ... for material units,
        /// `Slot.external` for the spool holder.
        public var unit: Int
        /// Position inside the unit, from 0.
        public var index: Int
        /// The filament's own colour; nil when the slot is empty.
        public var color: Color?
        /// Material as the printer names it: `PLA`, `PETG`, `ABS-GF`.
        public var material: String
        /// The slot feeding the nozzle now.
        public var active: Bool
        /// Percent left on the spool, when the printer knows it.
        public var remaining: Int?

        public static let external = 254

        public init(unit: Int, index: Int, color: Color?, material: String = "", active: Bool = false, remaining: Int? = nil) {
            self.unit = unit
            self.index = index
            self.color = color
            self.material = material
            self.active = active
            self.remaining = remaining
        }

        public var isEmpty: Bool { color == nil && material.isEmpty }
    }

    /// Something the printer wants looked at.
    public struct Problem: Equatable, Sendable {
        /// The code to look up, e.g. `HMS_0300_0100_0001_0007`.
        public var code: String
        /// The part it concerns, in a word or two (`AMS`, `Toolhead`).
        public var part: String?
        /// `fatal`, `serious`, `common` or `info`, when the printer grades it.
        public var severity: String?

        public init(code: String, part: String? = nil, severity: String? = nil) {
            self.code = code
            self.part = part
            self.severity = severity
        }
    }

    /// Stable id: the name in the settings.
    public var id: String
    /// Shown in the header: `X1C`.
    public var name: String
    public var link: Link = .connecting
    public var phase: Phase = .unknown
    /// The current step in words, e.g. "Heating bed" or "Filament ran out".
    public var stage: String?
    /// 0...1.
    public var progress: Double?
    /// The job's name.
    public var file: String?
    public var layer: Int?
    public var totalLayers: Int?
    public var secondsLeft: Int?
    /// One entry per nozzle; `activeNozzle` is the one printing.
    public var nozzles: [Heat] = []
    public var activeNozzle = 0
    public var bed: Heat?
    public var chamber: Heat?
    public var error: Problem?
    public var slots: [Slot] = []
    /// `Silent`, `Standard`, `Sport` or `Ludicrous`.
    public var speed: String?
    /// Wi-Fi signal in dBm.
    public var signal: Int?
    /// When the last report arrived.
    public var updatedAt: Date?
    /// When the last job ended, if Glance saw it end.
    public var endedAt: Date?

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    /// The nozzle that is printing (or the only one).
    public var hotend: Heat? {
        nozzles.indices.contains(activeNozzle) ? nozzles[activeNozzle] : nozzles.first
    }

    public var isOnline: Bool { link == .online }

    /// A job is on the printer: getting ready, printing or paused.
    public var isBusy: Bool {
        isOnline && (phase == .preparing || phase == .printing || phase == .paused)
    }

    /// When the job will be done, counted from the last report.
    public var finishDate: Date? {
        guard let secondsLeft, let updatedAt, phase == .printing || phase == .paused || phase == .preparing else { return nil }
        return updatedAt.addingTimeInterval(TimeInterval(secondsLeft))
    }
}

/// Supplies the printers a page shows. `printers()` is called once a second
/// from the render thread and must return at once (a copy of kept state).
public protocol PrinterSource: AnyObject {
    /// Every configured printer, in the order of the settings.
    func printers() -> [PrinterStatus]
}

/// The source when no printer is set up.
public final class NoPrinters: PrinterSource {
    public init() {}
    public func printers() -> [PrinterStatus] { [] }
}

/// Fixed printers for the simulator, screenshots and tests.
public final class SamplePrinterSource: PrinterSource {
    private let list: [PrinterStatus]

    public init(_ list: [PrinterStatus]) { self.list = list }

    public func printers() -> [PrinterStatus] { list }

    /// The simulator's wall clock (see glance-sim), so sample times read
    /// the same in every render.
    public static let now = Date(timeIntervalSince1970: 1_796_646_480)

    /// A printer in a given state, with two material units of four slots.
    public static func printer(
        _ phase: PrinterStatus.Phase, name: String = "X1C", link: PrinterStatus.Link = .online,
        units: Int = 2, _ change: (inout PrinterStatus) -> Void = { _ in }
    ) -> PrinterStatus {
        var p = PrinterStatus(id: name.lowercased(), name: name)
        p.link = link
        p.phase = phase
        p.updatedAt = now.addingTimeInterval(-2)
        p.file = "Glance case, tilted stand"
        p.totalLayers = 310
        p.speed = "Standard"
        p.signal = -52
        p.chamber = PrinterStatus.Heat(38)
        let spools: [(UInt32, String, Int)] = [
            (0x00AE42, "PLA", 64), (0x101010, "PLA", 12), (0xF4F4F0, "PETG", 88), (0xFF6A13, "PLA", 41),
            (0x0A6CF5, "PETG", 73), (0xF2D21B, "PLA", 97), (0x8E3FD8, "TPU", 55),
        ]
        let more: [(UInt32, String, Int)] = [
            (0xE5383B, "PLA", 80), (0x7CC4D5, "PETG", 35), (0x8A8D8F, "ABS", 60), (0xF7A8C4, "PLA", 92),
            (0x5B3A1E, "PLA", 20), (0xBECF00, "PETG", 68), (0x1F3A6E, "ASA", 47),
        ]
        var slots: [PrinterStatus.Slot] = []
        for unit in 0..<units {
            for index in 0..<4 {
                let n = unit * 4 + index
                // The eighth slot is empty; third and fourth units are full
                // but for the last slot.
                let spool = n < spools.count ? spools[n] : (n > spools.count && n < 15 ? more[n - 8] : nil)
                if let spool {
                    slots.append(.init(unit: unit, index: index, color: Color(spool.0), material: spool.1, remaining: spool.2))
                } else {
                    slots.append(.init(unit: unit, index: index, color: nil))
                }
            }
        }
        if units == 0 {
            slots.append(.init(unit: PrinterStatus.Slot.external, index: 0, color: Color(0x00AE42), material: "PLA", active: true))
        }
        p.slots = slots
        switch phase {
        case .printing:
            p.stage = "Printing"
            p.progress = 0.46
            p.layer = 142
            p.secondsLeft = 108 * 60
            p.nozzles = [.init(220, target: 220)]
            p.bed = .init(55, target: 55)
            if !p.slots.isEmpty, units > 0 { p.slots[0].active = true }
        case .preparing:
            p.stage = "Heating bed"
            p.progress = 0
            p.layer = 0
            p.secondsLeft = 154 * 60
            p.nozzles = [.init(96, target: 140)]
            p.bed = .init(41, target: 55)
            p.chamber = .init(27)
        case .paused:
            p.stage = "Filament ran out"
            p.progress = 0.71
            p.layer = 221
            p.secondsLeft = 47 * 60
            p.nozzles = [.init(219, target: 220)]
            p.bed = .init(55, target: 55)
            if p.slots.count > 1 { p.slots[1].active = true }
        case .finished:
            p.stage = nil
            p.progress = 1
            p.layer = 310
            p.secondsLeft = 0
            p.nozzles = [.init(74, target: nil)]
            p.bed = .init(43, target: nil)
            p.chamber = .init(33)
            p.endedAt = now.addingTimeInterval(-(18 * 60))
        case .failed:
            p.stage = nil
            p.progress = 0.38
            p.layer = 118
            p.nozzles = [.init(151, target: nil)]
            p.bed = .init(52, target: nil)
            p.error = .init(code: "HMS_0700_2000_0002_0001", part: "AMS", severity: "serious")
            p.endedAt = now.addingTimeInterval(-(4 * 60))
        case .cancelled:
            p.progress = 0.22
            p.layer = 67
            p.nozzles = [.init(88, target: nil)]
            p.bed = .init(47, target: nil)
            p.endedAt = now.addingTimeInterval(-(9 * 60))
        case .idle, .unknown:
            p.progress = nil
            p.file = "Cable clip x12"
            p.totalLayers = nil
            p.nozzles = [.init(27, target: nil)]
            p.bed = .init(24, target: nil)
            p.chamber = .init(25)
            p.endedAt = now.addingTimeInterval(-(3 * 3600 + 40 * 60))
        }
        change(&p)
        return p
    }
}
