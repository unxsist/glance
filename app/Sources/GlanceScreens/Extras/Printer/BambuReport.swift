import Foundation
import GlanceControl
import GlanceCore

/// What one Bambu Lab printer has said so far, and what that means.
///
/// The printer publishes `push_status` reports as JSON. The X1 series sends
/// the whole object every time; the P1 and A1 series send only what changed,
/// so every report is merged into the kept object and the page state is
/// read from the result. Field names and meanings follow the community
/// documentation (OpenBambuAPI's mqtt.md) and the Home Assistant
/// integration ha-bambulab; see docs/printer.md for what has not been seen
/// on a real printer.
///
/// A value type with no clock and no I/O: `apply` takes the time, so tests
/// replay reports and compare states.
public struct BambuPrinter: Sendable {
    /// The merged `print` object.
    public private(set) var print: JSONValue = .object([:])
    /// Status reports merged so far.
    public private(set) var reports = 0
    private var updatedAt: Date?
    private var endedAt: Date?
    private var cancelled = false
    private var lastPhase = PrinterStatus.Phase.unknown

    public init() {}

    // MARK: Merging

    /// Merges one message from the printer's report topic. Messages that
    /// are not status reports (answers to commands, log lines, version
    /// information) are ignored.
    /// - Returns: true when it was a status report.
    @discardableResult
    public mutating func apply(_ payload: Data, at time: Date) -> Bool {
        guard let json = try? JSONValue.parse(payload) else { return false }
        return apply(json, at: time)
    }

    @discardableResult
    public mutating func apply(_ message: JSONValue, at time: Date) -> Bool {
        guard let update = message["print"], case .object(var fields) = update else { return false }
        // Answers to commands also travel under `print`; only status counts.
        if let command = fields["command"]?.string, command.lowercased() != "push_status" { return false }
        fields.removeValue(forKey: "command")
        fields.removeValue(forKey: "sequence_id")
        // The printer says a print was stopped by the user with this code,
        // then clears it a moment later; remember it until the next job.
        if let code = fields["print_error"]?.double, Int(code) == BambuReport.cancelledByUser { cancelled = true }
        print = BambuReport.merge(print, .object(fields))
        reports += 1
        updatedAt = time

        let phase = BambuReport.phase(of: print, cancelled: cancelled)
        let busy: Set<PrinterStatus.Phase> = [.preparing, .printing, .paused]
        if busy.contains(phase), !busy.contains(lastPhase) {
            // A new job: the last one's ending no longer matters.
            endedAt = nil
            cancelled = false
        } else if !busy.contains(phase), busy.contains(lastPhase) {
            endedAt = time
        }
        lastPhase = phase
        return true
    }

    // MARK: Reading

    /// The page state of everything merged so far. `link` is left for the
    /// connection to fill in.
    public func status(id: String, name: String) -> PrinterStatus {
        var s = PrinterStatus(id: id, name: name)
        s.updatedAt = updatedAt
        s.endedAt = endedAt
        guard reports > 0 else { return s }
        let p = print
        s.phase = BambuReport.phase(of: p, cancelled: cancelled)
        s.stage = BambuReport.stageWords(of: p, phase: s.phase)
        if let percent = p["mc_percent"]?.double { s.progress = max(0, min(1, percent / 100)) }
        s.layer = BambuReport.int(p["layer_num"])
        if let total = BambuReport.int(p["total_layer_num"]), total > 0 { s.totalLayers = total }
        // Minutes: ha-bambulab adds the value to the clock as minutes.
        if let minutes = p["mc_remaining_time"]?.double, minutes >= 0 { s.secondsLeft = Int(minutes * 60) }
        s.file = BambuReport.jobName(of: p)
        (s.nozzles, s.activeNozzle) = BambuReport.nozzles(of: p)
        s.bed = BambuReport.heat(packed: p["device"]?["bed"]?["info"]?["temp"], current: p["bed_temper"], target: p["bed_target_temper"])
        s.chamber = BambuReport.heat(packed: p["device"]?["ctc"]?["info"]?["temp"], current: p["chamber_temper"], target: nil)
        s.error = BambuReport.problem(of: p)
        s.slots = BambuReport.slots(of: p)
        if let level = BambuReport.int(p["spd_lvl"]) { s.speed = [1: "Silent", 2: "Standard", 3: "Sport", 4: "Ludicrous"][level] }
        if let text = p["wifi_signal"]?.string {
            s.signal = Int(text.replacingOccurrences(of: "dBm", with: "").trimmingCharacters(in: .whitespaces))
        }
        if s.phase == .finished { s.progress = s.progress ?? 1 }
        return s
    }
}

/// The pure pieces of reading a Bambu report: the merge and each mapping.
public enum BambuReport {
    /// `print_error` 0x0300400C: the print was cancelled by the user.
    static let cancelledByUser = 50_348_044

    /// Health codes the printer uses for routine progress, not for trouble
    /// (first-layer inspection running).
    static let routineCodes: Set<String> = ["HMS_0C00_0300_0003_000B"]

    // MARK: Merge

    /// Merges `update` into `base`. Objects merge key by key. Lists whose
    /// items are objects carrying an `id` (material units, trays, nozzles)
    /// merge item by item on that id; other lists and plain values are
    /// replaced. A tray that arrives as nothing but its id is an empty slot
    /// and replaces what was kept.
    public static func merge(_ base: JSONValue, _ update: JSONValue) -> JSONValue {
        switch (base, update) {
        case (.object(var kept), .object(let new)):
            for (key, value) in new {
                kept[key] = kept[key].map { merge($0, value) } ?? value
            }
            return .object(kept)
        case (.array(let kept), .array(let new)):
            guard !new.isEmpty, new.allSatisfy({ identity($0) != nil }), kept.allSatisfy({ identity($0) != nil }) else { return update }
            var out = kept
            for item in new {
                let id = identity(item)
                if let at = out.firstIndex(where: { identity($0) == id }) {
                    out[at] = isBare(item) ? item : merge(out[at], item)
                } else {
                    out.append(item)
                }
            }
            return .array(out)
        default:
            return update
        }
    }

    /// An item's `id` as text (`"0"` and `0` are the same id).
    private static func identity(_ item: JSONValue) -> String? {
        guard case .object(let o) = item, let id = o["id"] else { return nil }
        if let s = id.string { return s }
        return int(id).map(String.init)
    }

    /// Only an id, with or without a `state`: how an empty tray is sent.
    private static func isBare(_ item: JSONValue) -> Bool {
        guard case .object(let o) = item else { return false }
        return Set(o.keys).isSubset(of: ["id", "state"])
    }

    // MARK: State

    static func phase(of p: JSONValue, cancelled: Bool) -> PrinterStatus.Phase {
        switch (p["gcode_state"]?.string ?? "").uppercased() {
        case "IDLE", "INIT": return .idle
        case "PREPARE", "SLICING": return .preparing
        case "RUNNING":
            // The printer counts heating, levelling and cleaning as running.
            let stage = stageID(of: p)
            let layer = int(p["layer_num"]) ?? 0
            if layer <= 0, let stage, preparation.contains(stage) { return .preparing }
            return .printing
        case "PAUSE": return .paused
        case "FINISH": return .finished
        case "FAILED":
            return cancelled || int(p["print_error"]) == cancelledByUser ? .cancelled : .failed
        default: return .unknown
        }
    }

    /// The current stage id: `stage._id` on newer firmware, else `stg_cur`.
    static func stageID(of p: JSONValue) -> Int? {
        int(p["stg_cur"]) ?? int(p["stage"]?["_id"])
    }

    /// Stages that come before the first layer.
    private static let preparation: Set<Int> = [
        1, 2, 3, 7, 8, 9, 11, 12, 13, 14, 15, 18, 19, 25, 29, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48, 49,
        51, 52, 53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 63, 64, 65, 66, 67, 68, 69, 70, 72, 73, 74, 75, 76, 77, 82,
    ]

    /// Stage ids in words. The ids are the printer firmware's; the list is
    /// the one ha-bambulab keeps (`CURRENT_STAGE_IDS`), worded for a small
    /// screen. -1 and 255 mean idle and have no words.
    static let stages: [Int: String] = [
        0: "Printing", 1: "Levelling bed", 2: "Heating bed", 3: "Vibration check", 4: "Changing filament",
        5: "Paused by G-code", 6: "Filament ran out", 7: "Heating nozzle", 8: "Calibrating extrusion",
        9: "Scanning bed", 10: "Inspecting first layer", 11: "Checking build plate", 12: "Calibrating lidar",
        13: "Homing", 14: "Cleaning nozzle", 15: "Checking nozzle heat", 16: "Paused by user",
        17: "Front cover fell off", 18: "Calibrating lidar", 19: "Calibrating flow", 20: "Nozzle heat fault",
        21: "Bed heat fault", 22: "Unloading filament", 23: "Skipped step", 24: "Loading filament",
        25: "Calibrating motors", 26: "Material unit lost", 27: "Heatbreak fan slow", 28: "Chamber heat fault",
        29: "Cooling chamber", 30: "Paused by G-code", 31: "Motor noise demo", 32: "Filament on nozzle",
        33: "Cutter error", 34: "First layer error", 35: "Nozzle clog", 36: "Checking accuracy",
        37: "Calibrating accuracy", 38: "Checking accuracy", 39: "Calibrating nozzle offset", 40: "Levelling bed hot",
        41: "Checking quick release", 42: "Checking door and cover", 43: "Calibrating laser", 44: "Checking platform",
        45: "Checking camera", 46: "Calibrating camera", 47: "Levelling bed", 48: "Levelling bed",
        49: "Heating chamber", 50: "Cooling bed", 51: "Printing test lines", 52: "Checking material",
        53: "Calibrating camera", 54: "Waiting for bed heat", 55: "Checking material", 56: "Calibrating cutter",
        57: "Measuring surface", 58: "Warming up", 59: "Homing blade", 60: "Calibrating camera",
        61: "Calibrating blade", 62: "Testing hotend swap", 63: "Settling chamber heat", 64: "Preparing hotend",
        65: "Calibrating clump check", 66: "Cleaning chamber air", 67: "Measuring rotary", 68: "Moving to purge chute",
        69: "Cooling nozzle", 70: "Moving to centre", 71: "Fitting arcs", 72: "Detecting hotend",
        73: "Checking plate alignment", 74: "Checking bed surface", 75: "Checking under bed", 76: "Priming nozzle",
        77: "Preparing material unit", 82: "Settling bed heat",
    ]

    /// Stages that are a reason for a pause.
    private static let pauseReasons: Set<Int> = [5, 6, 16, 17, 20, 21, 23, 26, 27, 28, 30, 32, 33, 34, 35]

    static func stageWords(of p: JSONValue, phase: PrinterStatus.Phase) -> String? {
        let id = stageID(of: p)
        switch phase {
        case .preparing:
            if (p["gcode_state"]?.string ?? "").uppercased() == "SLICING" { return "Slicing" }
            if let id, id != 0, let words = stages[id] { return words }
            return "Getting ready"
        case .printing:
            return id.flatMap { stages[$0] } ?? "Printing"
        case .paused:
            if let id, pauseReasons.contains(id), let words = stages[id] { return words }
            return "Paused"
        default:
            // After a job the printer keeps reporting the stage it was in.
            return nil
        }
    }

    static func jobName(of p: JSONValue) -> String? {
        if let name = p["subtask_name"]?.string?.trimmingCharacters(in: .whitespaces), !name.isEmpty { return name }
        guard var file = p["gcode_file"]?.string, !file.isEmpty else { return nil }
        if let slash = file.lastIndex(of: "/") { file = String(file[file.index(after: slash)...]) }
        for suffix in [".gcode.3mf", ".3mf", ".gcode"] where file.lowercased().hasSuffix(suffix) {
            file = String(file.dropLast(suffix.count))
            break
        }
        return file.isEmpty ? nil : file
    }

    // MARK: Heat

    /// A heater from a packed integer (newer firmware: low 16 bits the
    /// reading, high 16 bits the target) or, failing that, from the older
    /// pair of plain fields. A target of zero is no target.
    static func heat(packed: JSONValue?, current: JSONValue?, target: JSONValue?) -> PrinterStatus.Heat? {
        if let value = int(packed), value >= 0 {
            let goal = (value >> 16) & 0xFFFF
            return PrinterStatus.Heat(Double(value & 0xFFFF), target: goal > 0 ? Double(goal) : nil)
        }
        guard let now = current?.double else { return nil }
        let goal = target?.double ?? 0
        return PrinterStatus.Heat(now, target: goal > 0 ? goal : nil)
    }

    /// Every nozzle and which one prints. Machines with two nozzles list
    /// them under `device.extruder`; their old top-level fields only follow
    /// the active one.
    static func nozzles(of p: JSONValue) -> ([PrinterStatus.Heat], Int) {
        if let list = p["device"]?["extruder"]?["info"]?.array, !list.isEmpty {
            let sorted = list.sorted { (int($0["id"]) ?? 0) < (int($1["id"]) ?? 0) }
            let heats = sorted.compactMap { heat(packed: $0["temp"], current: nil, target: nil) }
            if !heats.isEmpty {
                // Low 4 bits: how many nozzles; the next 4: the active one.
                let active = ((int(p["device"]?["extruder"]?["state"]) ?? 0) >> 4) & 0xF
                return (heats, active < heats.count ? active : 0)
            }
        }
        if let one = heat(packed: nil, current: p["nozzle_temper"], target: p["nozzle_target_temper"]) { return ([one], 0) }
        return ([], 0)
    }

    // MARK: Trouble

    /// What the printer wants looked at: the gravest entry of its health
    /// list, else its print error. Notes of the lowest grade and routine
    /// codes are not trouble.
    static func problem(of p: JSONValue) -> PrinterStatus.Problem? {
        var found: [(rank: Int, problem: PrinterStatus.Problem)] = []
        for item in p["hms"]?.array ?? [] {
            guard let attr = int(item["attr"]), let code = int(item["code"]) else { continue }
            let text = healthCode(attr: attr, code: code)
            if routineCodes.contains(text) { continue }
            let grade = (code >> 16) & 0xFFFF
            let severity = [1: "fatal", 2: "serious", 3: "common", 4: "info"][grade]
            if severity == "info" { continue }
            found.append((severity == nil ? 9 : grade, PrinterStatus.Problem(code: text, part: part((attr >> 24) & 0xFF), severity: severity)))
        }
        if let worst = found.min(by: { $0.rank < $1.rank }) { return worst.problem }
        if let error = int(p["print_error"]), error != 0, error != cancelledByUser {
            let code = String(format: "%04X_%04X", (error >> 16) & 0xFFFF, error & 0xFFFF)
            return PrinterStatus.Problem(code: code, part: part((error >> 24) & 0xFF), severity: nil)
        }
        return nil
    }

    /// `HMS_0300_0100_0001_0007` from attr 50331904 and code 65543: the
    /// four 16-bit halves in hex, which is the key Bambu's help pages use.
    static func healthCode(attr: Int, code: Int) -> String {
        String(format: "HMS_%04X_%04X_%04X_%04X", (attr >> 16) & 0xFFFF, attr & 0xFFFF, (code >> 16) & 0xFFFF, code & 0xFFFF)
    }

    private static func part(_ module: Int) -> String? {
        [0x03: "Motion", 0x05: "Mainboard", 0x07: "AMS", 0x08: "Toolhead", 0x0C: "Camera"][module]
    }

    // MARK: Filament

    /// The filament positions: every slot of every material unit, plus the
    /// spool holder when it feeds the nozzle or is all there is.
    static func slots(of p: JSONValue) -> [PrinterStatus.Slot] {
        let ams = p["ams"]
        let now = int(ams?["tray_now"])
        let unitBits = bits(ams?["ams_exist_bits"])
        let trayBits = bits(ams?["tray_exist_bits"])
        var out: [PrinterStatus.Slot] = []
        let units = (ams?["ams"]?.array ?? []).compactMap { unit -> (Int, JSONValue)? in
            int(unit["id"]).map { ($0, unit) }
        }.sorted { $0.0 < $1.0 }
        for (unitID, unit) in units {
            // A unit that was unplugged stays in the merged list; the
            // printer's own bitmap says which are there.
            if let unitBits, unitID < 16, unitBits & (1 << unitID) == 0 { continue }
            let trays = (unit["tray"]?.array ?? []).compactMap { tray -> (Int, JSONValue)? in
                int(tray["id"]).map { ($0, tray) }
            }.sorted { $0.0 < $1.0 }
            for (trayID, tray) in trays {
                var slot = slot(tray, unit: unitID, index: trayID)
                if let trayBits, unitID < 4, trayID < 4, trayBits & (1 << (unitID * 4 + trayID)) == 0 {
                    slot = PrinterStatus.Slot(unit: unitID, index: trayID, color: nil)
                }
                if let now {
                    // Units 128 and up hold one spool and are named whole.
                    slot.active = unitID >= 128 ? now == unitID : (now < 128 && now >> 2 == unitID && now & 3 == trayID)
                }
                out.append(slot)
            }
        }
        let external = p["vt_tray"] ?? p["vir_slot"]?.array?.first
        if let external {
            var slot = slot(external, unit: PrinterStatus.Slot.external, index: 0)
            slot.active = now == 254
            if slot.active || (out.isEmpty && !slot.isEmpty) { out.append(slot) }
        }
        return out
    }

    private static func slot(_ tray: JSONValue, unit: Int, index: Int) -> PrinterStatus.Slot {
        let material = tray["tray_type"]?.string?.trimmingCharacters(in: .whitespaces) ?? ""
        var slot = PrinterStatus.Slot(unit: unit, index: index, color: color(tray["tray_color"]?.string), material: material)
        // A slot with no material named has no spool, whatever colour is left in it.
        if material.isEmpty { slot.color = nil }
        if let left = int(tray["remain"]), (0...100).contains(left) { slot.remaining = left }
        return slot
    }

    /// `RRGGBBAA` (or `RRGGBB`) to a colour; the alpha byte is dropped.
    /// All zeroes, alpha included, is how an unset colour is sent.
    static func color(_ hex: String?) -> Color? {
        guard let hex, hex.count == 8 || hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        if hex.count == 8 {
            if value == 0 { return nil }
            return Color(value >> 8)
        }
        return Color(value)
    }

    // MARK: Numbers

    /// The printer sends numbers as numbers or as text, depending on the
    /// field and the firmware.
    static func int(_ value: JSONValue?) -> Int? {
        guard let d = value?.double, d.rounded() == d, abs(d) < 9e15 else { return nil }
        return Int(d)
    }

    /// A bitmap sent as hex text (`"7"`, `"1f"`).
    private static func bits(_ value: JSONValue?) -> Int? {
        if let text = value?.string { return Int(text, radix: 16) }
        return int(value)
    }
}
