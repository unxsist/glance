import Foundation
import GlanceControl
import GlanceCore
import XCTest

@testable import GlanceScreens

/// Reading a Bambu Lab printer's reports: the merge and every mapping, on
/// made-up reports shaped like the community documentation's (OpenBambuAPI
/// mqtt.md) and like what ha-bambulab reads. No printer, no network.
final class BambuReportTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_796_646_480)

    func json(_ text: String) -> JSONValue { try! JSONValue.parse(text) }

    /// A printer that has received these `print` objects, one after another.
    func printer(_ reports: String...) -> BambuPrinter {
        var p = BambuPrinter()
        for (i, report) in reports.enumerated() {
            XCTAssertTrue(p.apply(Data(#"{"print": \#(report)}"#.utf8), at: t0.addingTimeInterval(Double(i))), report)
        }
        return p
    }

    func status(_ reports: String...) -> PrinterStatus {
        var p = BambuPrinter()
        for (i, report) in reports.enumerated() { p.apply(Data(#"{"print": \#(report)}"#.utf8), at: t0.addingTimeInterval(Double(i))) }
        return p.status(id: "x1c", name: "X1C")
    }

    // MARK: Merge

    func testAFullSnapshotThenChangesLosesNothing() {
        let snapshot = #"""
            {"command": "push_status", "sequence_id": "2021", "gcode_state": "RUNNING", "mc_percent": 46, "mc_remaining_time": 108,
             "layer_num": 142, "total_layer_num": 310, "subtask_name": "Desk stand", "nozzle_temper": 220, "nozzle_target_temper": 220,
             "bed_temper": 55, "bed_target_temper": 55, "chamber_temper": 38, "spd_lvl": 2, "wifi_signal": "-52dBm",
             "lights_report": [{"node": "chamber_light", "mode": "on"}],
             "ams": {"ams_exist_bits": "1", "tray_exist_bits": "3", "tray_now": "0", "ams": [{"id": "0", "humidity": "4", "tray": [
                {"id": "0", "tray_type": "PLA", "tray_color": "00AE42FF", "remain": 64},
                {"id": "1", "tray_type": "PETG", "tray_color": "F4F4F0FF", "remain": 88},
                {"id": "2"}, {"id": "3"}]}]}}
            """#
        var p = printer(snapshot)
        let whole = p.status(id: "x1c", name: "X1C")
        XCTAssertEqual(whole.slots.map(\.material), ["PLA", "PETG", "", ""])

        // A P1 sends one value at a time.
        p.apply(json(#"{"print": {"command": "push_status", "mc_percent": 47, "sequence_id": "2022"}}"#), at: t0.addingTimeInterval(30))
        var s = p.status(id: "x1c", name: "X1C")
        XCTAssertEqual(s.progress, 0.47)
        var expected = whole
        expected.progress = 0.47
        expected.updatedAt = t0.addingTimeInterval(30)
        XCTAssertEqual(s, expected, "everything else is as it was")

        // A spool is put into the third slot: the tray arrives with its fields.
        p.apply(json(#"{"print": {"ams": {"tray_exist_bits": "7", "ams": [{"id": "0", "tray": [{"id": "2", "tray_type": "TPU", "tray_color": "8E3FD8FF", "remain": 100}]}]}}}"#), at: t0.addingTimeInterval(31))
        s = p.status(id: "x1c", name: "X1C")
        XCTAssertEqual(s.slots.map(\.material), ["PLA", "PETG", "TPU", ""])
        XCTAssertEqual(s.slots[2].color, Color(0x8E3FD8))
        XCTAssertEqual(s.slots[0], whole.slots[0])
        XCTAssertEqual(s.slots[1], whole.slots[1])
        XCTAssertEqual(p.print["ams"]?["ams"]?.array?.first?["humidity"]?.string, "4", "the unit's own fields stay")

        // And taken out again: nothing but the id.
        p.apply(json(#"{"print": {"ams": {"tray_exist_bits": "3", "ams": [{"id": "0", "tray": [{"id": "2"}]}]}}}"#), at: t0.addingTimeInterval(32))
        s = p.status(id: "x1c", name: "X1C")
        XCTAssertTrue(s.slots[2].isEmpty)
        XCTAssertNil(p.print["ams"]?["ams"]?.array?.first?["tray"]?.array?[2]["tray_type"])
        XCTAssertEqual(p.reports, 4)
        // The envelope is not state.
        XCTAssertNil(p.print["command"])
        XCTAssertNil(p.print["sequence_id"])
    }

    func testMergeRules() {
        func merged(_ a: String, _ b: String) -> JSONValue { BambuReport.merge(json(a), json(b)) }
        // Objects merge key by key, to any depth.
        XCTAssertEqual(merged(#"{"a": 1, "b": {"c": 2, "d": 3}}"#, #"{"b": {"d": 4, "e": 5}, "f": 6}"#), json(#"{"a": 1, "b": {"c": 2, "d": 4, "e": 5}, "f": 6}"#))
        // Lists of things with an id merge on the id, text or number alike.
        XCTAssertEqual(
            merged(#"[{"id": "0", "x": 1}, {"id": "1", "x": 2}]"#, #"[{"id": 1, "y": 3}, {"id": "2", "x": 4}]"#),
            json(#"[{"id": "0", "x": 1}, {"id": 1, "x": 2, "y": 3}, {"id": "2", "x": 4}]"#))
        // An item that is only its id (with or without a state) is an empty slot.
        XCTAssertEqual(merged(#"[{"id": "0", "tray_type": "PLA"}]"#, #"[{"id": "0", "state": 10}]"#), json(#"[{"id": "0", "state": 10}]"#))
        // Other lists and plain values are replaced whole.
        XCTAssertEqual(merged(#"{"hms": [{"attr": 1, "code": 2}]}"#, #"{"hms": []}"#), json(#"{"hms": []}"#))
        XCTAssertEqual(merged(#"{"s_obj": [1, 2, 3]}"#, #"{"s_obj": [4]}"#), json(#"{"s_obj": [4]}"#))
        XCTAssertEqual(merged(#"{"a": {"b": 1}}"#, #"{"a": 7}"#), json(#"{"a": 7}"#))
        XCTAssertEqual(merged(#"{"a": 7}"#, #"{"a": {"b": 1}}"#), json(#"{"a": {"b": 1}}"#))
        XCTAssertEqual(merged(#"{"a": 1}"#, #"{"a": null}"#), json(#"{"a": null}"#))
    }

    func testWhatIsNotAStatusReportIsNotMerged() {
        var p = BambuPrinter()
        XCTAssertFalse(p.apply(Data("not json".utf8), at: t0))
        XCTAssertFalse(p.apply(json(#"{"info": {"command": "get_version", "module": []}}"#), at: t0))
        XCTAssertFalse(p.apply(json(#"{"print": {"command": "gcode_line", "result": "success", "gcode_state": "IDLE"}}"#), at: t0))
        XCTAssertFalse(p.apply(json(#"{"print": {"command": "project_file", "result": "success"}}"#), at: t0))
        XCTAssertFalse(p.apply(json(#"{"print": 5}"#), at: t0))
        XCTAssertFalse(p.apply(json(#"{"system": {"command": "ledctrl"}}"#), at: t0))
        XCTAssertEqual(p.reports, 0)
        let nothing = p.status(id: "x1c", name: "X1C")
        XCTAssertEqual(nothing, PrinterStatus(id: "x1c", name: "X1C"))
        // Reports without a `command` are taken as status (some firmware omits it).
        XCTAssertTrue(p.apply(json(#"{"print": {"gcode_state": "IDLE"}}"#), at: t0))
        XCTAssertTrue(p.apply(json(#"{"print": {"command": "PUSH_STATUS", "bed_temper": 24}}"#), at: t0))
        XCTAssertEqual(p.status(id: "x", name: "X").phase, .idle)
    }

    // MARK: State

    func testEveryStateThePrinterNames() {
        let cases: [(String, PrinterStatus.Phase)] = [
            ("IDLE", .idle), ("INIT", .idle), ("PREPARE", .preparing), ("SLICING", .preparing), ("RUNNING", .printing),
            ("PAUSE", .paused), ("FINISH", .finished), ("FAILED", .failed),
            ("running", .printing), ("Finish", .finished),
            // A word from firmware newer than this code: say so, do not guess.
            ("OFFLINE", .unknown), ("UPGRADING", .unknown), ("", .unknown),
        ]
        for (word, phase) in cases {
            XCTAssertEqual(status(#"{"gcode_state": "\#(word)", "layer_num": 3}"#).phase, phase, word)
        }
        XCTAssertEqual(status(#"{"bed_temper": 24}"#).phase, .unknown, "no state at all")
        XCTAssertEqual(status(#"{"gcode_state": 7}"#).phase, .unknown, "a number where a word belongs")
        XCTAssertEqual(status(#"{"gcode_state": "SLICING"}"#).stage, "Slicing")
    }

    func testRunningBeforeTheFirstLayerIsGettingReady() {
        XCTAssertEqual(status(#"{"gcode_state": "RUNNING", "stg_cur": 2, "layer_num": 0}"#).phase, .preparing)
        XCTAssertEqual(status(#"{"gcode_state": "RUNNING", "stg_cur": 2, "layer_num": 0}"#).stage, "Heating bed")
        XCTAssertEqual(status(#"{"gcode_state": "RUNNING", "stg_cur": 14}"#).phase, .preparing, "no layer yet")
        XCTAssertEqual(status(#"{"gcode_state": "RUNNING", "stg_cur": 13, "layer_num": 0}"#).stage, "Homing")
        // The same stage in the middle of a print is the print.
        XCTAssertEqual(status(#"{"gcode_state": "RUNNING", "stg_cur": 2, "layer_num": 40}"#).phase, .printing)
        XCTAssertEqual(status(#"{"gcode_state": "RUNNING", "stg_cur": 4, "layer_num": 40}"#).stage, "Changing filament")
        // Stage 0 and "no stage" are plain printing.
        XCTAssertEqual(status(#"{"gcode_state": "RUNNING", "stg_cur": 0, "layer_num": 0}"#).phase, .printing)
        XCTAssertEqual(status(#"{"gcode_state": "RUNNING", "stg_cur": -1, "layer_num": 1}"#).stage, "Printing")
        XCTAssertEqual(status(#"{"gcode_state": "RUNNING", "stg_cur": 255, "layer_num": 1}"#).stage, "Printing")
        XCTAssertEqual(status(#"{"gcode_state": "RUNNING", "stg_cur": 999, "layer_num": 1}"#).stage, "Printing", "a stage newer than the table")
        XCTAssertEqual(status(#"{"gcode_state": "PREPARE", "stg_cur": 0}"#).stage, "Getting ready")
        // Newer firmware moves the id.
        XCTAssertEqual(status(#"{"gcode_state": "RUNNING", "layer_num": 0, "stage": {"_id": 7}}"#).stage, "Heating nozzle")
        XCTAssertEqual(status(#"{"gcode_state": "PAUSE", "stage": {"_id": 6}}"#).stage, "Filament ran out")
    }

    func testPausesSayWhyWhenThePrinterDoes() {
        XCTAssertEqual(status(#"{"gcode_state": "PAUSE", "stg_cur": 16}"#).stage, "Paused by user")
        XCTAssertEqual(status(#"{"gcode_state": "PAUSE", "stg_cur": 6}"#).stage, "Filament ran out")
        XCTAssertEqual(status(#"{"gcode_state": "PAUSE", "stg_cur": 17}"#).stage, "Front cover fell off")
        XCTAssertEqual(status(#"{"gcode_state": "PAUSE", "stg_cur": 35}"#).stage, "Nozzle clog")
        XCTAssertEqual(status(#"{"gcode_state": "PAUSE", "stg_cur": 0}"#).stage, "Paused")
        XCTAssertEqual(status(#"{"gcode_state": "PAUSE"}"#).stage, "Paused")
        // After a job the stage it ended in is not news.
        XCTAssertNil(status(#"{"gcode_state": "FINISH", "stg_cur": 14}"#).stage)
        XCTAssertNil(status(#"{"gcode_state": "IDLE", "stg_cur": 2}"#).stage)
    }

    func testStageWordsFitTheirLine() {
        XCTAssertGreaterThan(BambuReport.stages.count, 70)
        for (id, words) in BambuReport.stages {
            XCTAssertFalse(words.isEmpty, "\(id)")
            XCTAssertLessThanOrEqual(words.count, 25, "\(id): \(words)")
        }
    }

    func testProgressLayersAndTime() {
        let s = status(#"{"gcode_state": "RUNNING", "mc_percent": 46, "layer_num": 142, "total_layer_num": 310, "mc_remaining_time": 108}"#)
        XCTAssertEqual(s.progress, 0.46)
        XCTAssertEqual(s.layer, 142)
        XCTAssertEqual(s.totalLayers, 310)
        // Minutes: ha-bambulab adds the value to the clock as minutes.
        XCTAssertEqual(s.secondsLeft, 6480)
        XCTAssertEqual(s.finishDate, t0.addingTimeInterval(6480))
        // Out of range, missing, or sent as text.
        XCTAssertEqual(status(#"{"gcode_state": "RUNNING", "mc_percent": 140}"#).progress, 1)
        XCTAssertEqual(status(#"{"gcode_state": "RUNNING", "mc_percent": -3}"#).progress, 0)
        XCTAssertNil(status(#"{"gcode_state": "RUNNING"}"#).progress)
        XCTAssertNil(status(#"{"gcode_state": "RUNNING", "mc_remaining_time": -1}"#).secondsLeft)
        XCTAssertNil(status(#"{"gcode_state": "RUNNING", "total_layer_num": 0}"#).totalLayers)
        XCTAssertEqual(status(#"{"gcode_state": "RUNNING", "layer_num": "12", "mc_percent": "30"}"#).layer, 12)
        XCTAssertEqual(status(#"{"gcode_state": "FINISH"}"#).progress, 1, "finished is all of it")
        XCTAssertEqual(status(#"{"gcode_state": "FINISH", "mc_percent": 100, "mc_remaining_time": 0}"#).finishDate, nil)
    }

    func testTheJobsName() {
        XCTAssertEqual(status(#"{"subtask_name": "Desk stand, tilted", "gcode_file": "/data/Metadata/plate_1.gcode"}"#).file, "Desk stand, tilted")
        XCTAssertEqual(status(#"{"subtask_name": "", "gcode_file": "/sdcard/models/Cable clip x12.gcode.3mf"}"#).file, "Cable clip x12")
        XCTAssertEqual(status(#"{"gcode_file": "benchy.3mf"}"#).file, "benchy")
        XCTAssertEqual(status(#"{"gcode_file": "Plate.GCODE"}"#).file, "Plate")
        XCTAssertEqual(status(#"{"subtask_name": "  ", "gcode_file": ""}"#).file, nil)
        XCTAssertEqual(status(#"{"gcode_state": "IDLE"}"#).file, nil)
    }

    // MARK: Heat

    func testTemperaturesFromTheOlderFields() {
        let s = status(#"{"nozzle_temper": 219.5, "nozzle_target_temper": 220, "bed_temper": 54.9, "bed_target_temper": 55, "chamber_temper": 38}"#)
        XCTAssertEqual(s.nozzles, [PrinterStatus.Heat(219.5, target: 220)])
        XCTAssertEqual(s.hotend, PrinterStatus.Heat(219.5, target: 220))
        XCTAssertEqual(s.bed, PrinterStatus.Heat(54.9, target: 55))
        XCTAssertEqual(s.chamber, PrinterStatus.Heat(38))
        // Off is a target of zero.
        let cold = status(#"{"nozzle_temper": 26, "nozzle_target_temper": 0, "bed_temper": 24, "bed_target_temper": 0}"#)
        XCTAssertNil(cold.hotend?.target)
        XCTAssertNil(cold.bed?.target)
        XCTAssertEqual(cold.bed?.isHeating, false)
        // A printer without a chamber sensor sends none.
        XCTAssertNil(cold.chamber)
        XCTAssertEqual(status(#"{"gcode_state": "IDLE"}"#).nozzles, [])
        XCTAssertNil(status(#"{"gcode_state": "IDLE"}"#).hotend)
    }

    func testTemperaturesPackedIntoOneNumber() {
        // Newer firmware: the low 16 bits are the reading, the high 16 the target.
        XCTAssertEqual(BambuReport.heat(packed: JSONValue(14_418_140), current: nil, target: nil), PrinterStatus.Heat(220, target: 220))
        XCTAssertEqual(BambuReport.heat(packed: JSONValue(3_932_220), current: nil, target: nil), PrinterStatus.Heat(60, target: 60))
        XCTAssertEqual(BambuReport.heat(packed: JSONValue(38), current: nil, target: nil), PrinterStatus.Heat(38))
        XCTAssertEqual(BambuReport.heat(packed: JSONValue((255 << 16) | 180), current: nil, target: nil), PrinterStatus.Heat(180, target: 255))

        let s = status(#"""
            {"nozzle_temper": 26, "bed_temper": 25, "chamber_temper": 5,
             "device": {"bed": {"info": {"temp": 3932220}}, "ctc": {"info": {"temp": 38}},
                        "extruder": {"state": 18, "info": [{"id": 1, "temp": 14418140}, {"id": 0, "temp": 30}]}}}
            """#)
        // The packed values win over the older fields.
        XCTAssertEqual(s.bed, PrinterStatus.Heat(60, target: 60))
        XCTAssertEqual(s.chamber, PrinterStatus.Heat(38))
        // Two nozzles, listed by id; `state` 0x12 says two, and the second prints.
        XCTAssertEqual(s.nozzles, [PrinterStatus.Heat(30), PrinterStatus.Heat(220, target: 220)])
        XCTAssertEqual(s.activeNozzle, 1)
        XCTAssertEqual(s.hotend, PrinterStatus.Heat(220, target: 220))
        // An active nozzle that is not in the list falls back to the first.
        XCTAssertEqual(status(#"{"device": {"extruder": {"state": 49, "info": [{"id": 0, "temp": 200}]}}}"#).activeNozzle, 0)
    }

    func testHeating() {
        XCTAssertTrue(PrinterStatus.Heat(96, target: 140).isHeating)
        XCTAssertFalse(PrinterStatus.Heat(138, target: 140).isHeating, "close enough")
        XCTAssertFalse(PrinterStatus.Heat(74).isHeating)
        XCTAssertNil(PrinterStatus.Heat(74, target: 0).target)
        XCTAssertNil(PrinterStatus.Heat(74, target: -1).target)
    }

    // MARK: Trouble

    func testAHealthCodeAsBambusHelpPagesWriteIt() {
        // attr 0x03000100, code 0x00010007.
        XCTAssertEqual(BambuReport.healthCode(attr: 50_331_904, code: 65543), "HMS_0300_0100_0001_0007")
        let s = status(#"{"gcode_state": "FAILED", "print_error": 117473286, "hms": [{"attr": 50331904, "code": 65543}]}"#)
        XCTAssertEqual(s.phase, .failed)
        XCTAssertEqual(s.error, PrinterStatus.Problem(code: "HMS_0300_0100_0001_0007", part: "Motion", severity: "fatal"))
    }

    func testTheGravestEntryIsTheOneShownAndNotesAreNotTrouble() {
        // common (3) on the toolhead, serious (2) on the material unit, info (4) on the camera.
        let list = #"[{"attr": 134217984, "code": 196609}, {"attr": 117506304, "code": 131073}, {"attr": 201326592, "code": 262145}]"#
        XCTAssertEqual(status(#"{"gcode_state": "PAUSE", "hms": \#(list)}"#).error, PrinterStatus.Problem(code: "HMS_0701_0100_0002_0001", part: "AMS", severity: "serious"))
        // Only a note: nothing to look at.
        XCTAssertNil(status(#"{"gcode_state": "RUNNING", "hms": [{"attr": 201326592, "code": 262145}]}"#).error)
        // The first-layer inspection announces itself with a health code.
        XCTAssertEqual(BambuReport.healthCode(attr: 0x0C00_0300, code: 0x0003_000B), "HMS_0C00_0300_0003_000B")
        XCTAssertNil(status(#"{"gcode_state": "RUNNING", "hms": [{"attr": 201327360, "code": 196619}]}"#).error)
        // A grade this version does not know is still shown.
        XCTAssertEqual(status(#"{"hms": [{"attr": 83886080, "code": 589825}]}"#).error, PrinterStatus.Problem(code: "HMS_0500_0000_0009_0001", part: "Mainboard", severity: nil))
        // Entries that are not codes are skipped.
        XCTAssertNil(status(#"{"hms": [{"attr": "x"}, 5, {}]}"#).error)
    }

    func testAPrintErrorWithoutAHealthEntry() {
        // 0x07008006.
        XCTAssertEqual(status(#"{"gcode_state": "FAILED", "print_error": 117473286}"#).error, PrinterStatus.Problem(code: "0700_8006", part: "AMS", severity: nil))
        XCTAssertNil(status(#"{"gcode_state": "RUNNING", "print_error": 0}"#).error)
    }

    func testAStopByTheUserIsNotAFailureEvenAfterTheCodeIsCleared() {
        var p = printer(#"{"gcode_state": "RUNNING", "layer_num": 20, "mc_percent": 22}"#)
        p.apply(json(#"{"print": {"gcode_state": "FAILED", "print_error": 50348044}}"#), at: t0.addingTimeInterval(60))
        XCTAssertEqual(p.status(id: "x", name: "X").phase, .cancelled)
        XCTAssertNil(p.status(id: "x", name: "X").error)
        XCTAssertEqual(p.status(id: "x", name: "X").endedAt, t0.addingTimeInterval(60))
        p.apply(json(#"{"print": {"print_error": 0}}"#), at: t0.addingTimeInterval(62))
        XCTAssertEqual(p.status(id: "x", name: "X").phase, .cancelled)
        XCTAssertEqual(p.status(id: "x", name: "X").endedAt, t0.addingTimeInterval(60), "the ending keeps its time")
        // The next job starts clean, and a real failure in it is a failure.
        p.apply(json(#"{"print": {"gcode_state": "RUNNING", "layer_num": 1}}"#), at: t0.addingTimeInterval(600))
        XCTAssertEqual(p.status(id: "x", name: "X").phase, .printing)
        XCTAssertNil(p.status(id: "x", name: "X").endedAt)
        p.apply(json(#"{"print": {"gcode_state": "FAILED", "print_error": 117473286}}"#), at: t0.addingTimeInterval(700))
        XCTAssertEqual(p.status(id: "x", name: "X").phase, .failed)
    }

    func testWhenAJobEnded() {
        var p = printer(#"{"gcode_state": "FINISH", "mc_percent": 100}"#)
        XCTAssertNil(p.status(id: "x", name: "X").endedAt, "it was over before Glance looked: no time to show")
        p.apply(json(#"{"print": {"gcode_state": "PREPARE"}}"#), at: t0.addingTimeInterval(10))
        p.apply(json(#"{"print": {"gcode_state": "RUNNING", "layer_num": 1}}"#), at: t0.addingTimeInterval(20))
        p.apply(json(#"{"print": {"gcode_state": "PAUSE"}}"#), at: t0.addingTimeInterval(30))
        p.apply(json(#"{"print": {"gcode_state": "RUNNING"}}"#), at: t0.addingTimeInterval(40))
        XCTAssertNil(p.status(id: "x", name: "X").endedAt)
        p.apply(json(#"{"print": {"gcode_state": "FINISH"}}"#), at: t0.addingTimeInterval(50))
        p.apply(json(#"{"print": {"bed_temper": 40}}"#), at: t0.addingTimeInterval(90))
        XCTAssertEqual(p.status(id: "x", name: "X").endedAt, t0.addingTimeInterval(50))
        XCTAssertEqual(p.status(id: "x", name: "X").updatedAt, t0.addingTimeInterval(90))
    }

    // MARK: Filament

    func testColours() {
        XCTAssertEqual(BambuReport.color("00AE42FF"), Color(0x00AE42))
        XCTAssertEqual(BambuReport.color("000000FF"), Color(0x000000), "black is a colour")
        XCTAssertEqual(BambuReport.color("f4f4f0ff"), Color(0xF4F4F0))
        XCTAssertEqual(BambuReport.color("FF6A13"), Color(0xFF6A13))
        XCTAssertNil(BambuReport.color("00000000"), "unset")
        XCTAssertNil(BambuReport.color(""))
        XCTAssertNil(BambuReport.color(nil))
        XCTAssertNil(BambuReport.color("GGGGGGFF"))
        XCTAssertNil(BambuReport.color("FFF"))
    }

    func testWhichSlotFeedsTheNozzle() {
        func active(_ now: String) -> [[Int]] {
            status(#"""
                {"ams": {"tray_now": \#(now), "ams": [
                    {"id": "0", "tray": [{"id": "0", "tray_type": "PLA", "tray_color": "00AE42FF"}, {"id": "1", "tray_type": "PLA", "tray_color": "101010FF"}]},
                    {"id": "1", "tray": [{"id": "0", "tray_type": "PETG", "tray_color": "0A6CF5FF"}, {"id": "1", "tray_type": "PLA", "tray_color": "F2D21BFF"}]}]},
                 "vt_tray": {"id": "254", "tray_type": "ABS", "tray_color": "FFFFFFFF"}}
                """#).slots.filter(\.active).map { [$0.unit, $0.index] }
        }
        XCTAssertEqual(active(#""0""#), [[0, 0]])
        XCTAssertEqual(active(#""1""#), [[0, 1]])
        XCTAssertEqual(active(#""4""#), [[1, 0]])
        XCTAssertEqual(active("5"), [[1, 1]], "sent as a number")
        XCTAssertEqual(active(#""255""#), [], "nothing loaded")
        XCTAssertEqual(active(#""254""#), [[254, 0]], "the spool holder, which is then listed too")
        XCTAssertEqual(active(#""9""#), [], "a slot that is not there")
    }

    func testTheSpoolHolderIsListedOnlyWhenItMatters() {
        let holder = #""vt_tray": {"id": "254", "tray_type": "PETG", "tray_color": "FF6A13FF", "remain": -1}"#
        // With material units and the holder idle: units only.
        let with = status(#"{"ams": {"tray_now": "0", "ams": [{"id": "0", "tray": [{"id": "0", "tray_type": "PLA", "tray_color": "00AE42FF"}]}]}, \#(holder)}"#)
        XCTAssertEqual(with.slots.map(\.unit), [0])
        // No unit at all: the holder is the filament.
        let without = status(#"{"ams": {"tray_now": "255", "ams": []}, \#(holder)}"#)
        XCTAssertEqual(without.slots, [PrinterStatus.Slot(unit: 254, index: 0, color: Color(0xFF6A13), material: "PETG")])
        // No unit and nothing on the holder: nothing to draw.
        XCTAssertEqual(status(#"{"vt_tray": {"id": "254", "tray_type": "", "tray_color": "00000000"}}"#).slots, [])
        XCTAssertEqual(status(#"{"gcode_state": "IDLE"}"#).slots, [])
        // Newer firmware lists it under another name.
        XCTAssertEqual(status(#"{"ams": {"tray_now": "254"}, "vir_slot": [{"id": "254", "tray_type": "PLA", "tray_color": "00AE42FF"}]}"#).slots.map(\.active), [true])
    }

    func testThePrintersBitmapsDecideWhatIsThere() {
        let units = #"""
            [{"id": "0", "tray": [{"id": "0", "tray_type": "PLA", "tray_color": "00AE42FF", "remain": 64}, {"id": "1", "tray_type": "PLA", "tray_color": "101010FF", "remain": 120}]},
             {"id": "1", "tray": [{"id": "0", "tray_type": "PETG", "tray_color": "0A6CF5FF", "remain": -1}]}]
            """#
        // Unit B was unplugged: it stays in the merged list, the bitmap says it is gone.
        let one = status(#"{"ams": {"ams_exist_bits": "1", "tray_exist_bits": "3", "ams": \#(units)}}"#)
        XCTAssertEqual(one.slots.map(\.unit), [0, 0])
        // A tray the bitmap calls empty is empty, whatever fields linger.
        let gone = status(#"{"ams": {"ams_exist_bits": "3", "tray_exist_bits": "11", "ams": \#(units)}}"#)
        XCTAssertEqual(gone.slots.map(\.isEmpty), [false, true, false])
        // Percent left only when it is one.
        let all = status(#"{"ams": {"ams": \#(units)}}"#)
        XCTAssertEqual(all.slots.map(\.remaining), [64, nil, nil])
        // The single-spool units are numbered from 128 and named whole in tray_now.
        let single = status(#"{"ams": {"tray_now": "128", "ams": [{"id": "128", "tray": [{"id": "0", "tray_type": "PA-CF", "tray_color": "202020FF"}]}]}}"#)
        XCTAssertEqual(single.slots, [PrinterStatus.Slot(unit: 128, index: 0, color: Color(0x202020), material: "PA-CF", active: true)])
    }

    func testTheSmallFields() {
        XCTAssertEqual(status(#"{"spd_lvl": 1}"#).speed, "Silent")
        XCTAssertEqual(status(#"{"spd_lvl": 4}"#).speed, "Ludicrous")
        XCTAssertNil(status(#"{"spd_lvl": 9}"#).speed)
        XCTAssertEqual(status(#"{"wifi_signal": "-52dBm"}"#).signal, -52)
        XCTAssertNil(status(#"{"wifi_signal": "weak"}"#).signal)
        XCTAssertEqual(status(#"{"gcode_state": "IDLE"}"#).updatedAt, t0)
    }
}

/// The page: which printer it shows, taps, its words, and that every state
/// draws.
final class PrinterScreenTests: XCTestCase {
    typealias S = SamplePrinterSource
    let now = SamplePrinterSource.now
    let utc = TimeZone(identifier: "UTC")!

    func testThePrinterThatNeedsYouOrIsBusyIsTheOneShown() {
        let idle = S.printer(.idle, name: "A")
        let printing = S.printer(.printing, name: "B")
        let paused = S.printer(.paused, name: "C")
        let failed = S.printer(.failed, name: "D")
        let done = S.printer(.finished, name: "E")
        let away = S.printer(.printing, name: "F", link: .offline(.unreachable))
        XCTAssertNil(PrinterScreen.choose([], picked: nil))
        XCTAssertEqual(PrinterScreen.choose([idle], picked: nil), 0)
        XCTAssertEqual(PrinterScreen.choose([idle, done, printing], picked: nil), 2)
        XCTAssertEqual(PrinterScreen.choose([printing, paused, failed], picked: nil), 1, "a pause waits for a person")
        XCTAssertEqual(PrinterScreen.choose([away, idle], picked: nil), 1, "a printer that cannot be heard does not take the page")
        XCTAssertEqual(PrinterScreen.choose([idle, failed, done], picked: nil), 1)
        XCTAssertEqual(PrinterScreen.choose([S.printer(.printing, name: "one"), S.printer(.printing, name: "two")], picked: nil), 0, "the first, on a tie")
        // The tapped one, while it exists.
        XCTAssertEqual(PrinterScreen.choose([idle, printing], picked: "a"), 0)
        XCTAssertEqual(PrinterScreen.choose([idle, printing], picked: "gone"), 1)
        // Every phase has its place.
        let ranks = PrinterStatus.Phase.allCases.map { PrinterScreen.rank(S.printer($0)) }
        XCTAssertEqual(Set(ranks).count, ranks.count)
        XCTAssertEqual(PrinterScreen.rank(S.printer(.printing, link: .connecting)), 9)
    }

    func picture(_ screen: Screen, time: Double = 1) -> [UInt32] {
        let canvas = Canvas(width: Display.width, height: Display.height)
        screen.draw(canvas, RenderContext(time: time, date: now))
        return canvas.bitmap.pixels
    }

    func testATapOnTheHeaderShowsTheNextPrinterForAWhile() {
        let list = [S.printer(.printing, name: "X1C"), S.printer(.idle, name: "P1S"), S.printer(.finished, name: "A1")]
        let screen = PrinterScreen(source: S(list))
        screen.timeZone = utc
        func alone(_ i: Int) -> [UInt32] { picture(PrinterScreen(source: S([list[i]]))) }
        let first = picture(screen)
        XCTAssertNotEqual(first, alone(0), "the other printers are named in the header")

        // Outside the header a tap is not the page's.
        XCTAssertFalse(screen.handle(.tap(Point(160, 150)), RenderContext(time: 2, date: now)))
        XCTAssertFalse(screen.handle(.longPress(Point(20, 30)), RenderContext(time: 2, date: now)))
        XCTAssertTrue(screen.handle(.tap(Point(20, 30)), RenderContext(time: 2, date: now)))
        let second = picture(screen, time: 3)
        XCTAssertNotEqual(second, first)
        XCTAssertTrue(screen.handle(.tap(Point(20, 30)), RenderContext(time: 4, date: now)))
        let third = picture(screen, time: 5)
        XCTAssertNotEqual(third, second)
        XCTAssertNotEqual(third, first)
        // Round again to the first.
        XCTAssertTrue(screen.handle(.tap(Point(20, 30)), RenderContext(time: 6, date: now)))
        XCTAssertEqual(picture(screen, time: 7), first)

        // The choice holds, then the busiest printer has the page again.
        XCTAssertTrue(screen.handle(.tap(Point(20, 30)), RenderContext(time: 8, date: now)))
        XCTAssertEqual(picture(screen, time: 8 + PrinterScreen.pickHold - 1), second)
        XCTAssertEqual(picture(screen, time: 8 + PrinterScreen.pickHold + 1), first)
    }

    func testWithOnePrinterThereIsNothingToSwitch() {
        let screen = PrinterScreen(source: S([S.printer(.printing)]))
        _ = picture(screen)
        XCTAssertFalse(screen.handle(.tap(Point(20, 30)), RenderContext(time: 2, date: now)))
        let empty = PrinterScreen(source: NoPrinters())
        _ = picture(empty)
        XCTAssertFalse(empty.handle(.tap(Point(20, 30)), RenderContext(time: 2, date: now)))
    }

    func testThePageFollowsItsSource() {
        final class Live: PrinterSource {
            var list: [PrinterStatus] = []
            func printers() -> [PrinterStatus] { list }
        }
        let live = Live()
        let screen = PrinterScreen(source: live)
        let setup = picture(screen)
        live.list = [S.printer(.printing)]
        let printing = picture(screen, time: 2)
        XCTAssertNotEqual(printing, setup)
        live.list[0].progress = 0.47
        XCTAssertNotEqual(picture(screen, time: 3), printing)
        live.list = []
        XCTAssertEqual(picture(screen, time: 4), setup)
    }

    func testTimesInWords() {
        XCTAssertEqual(PrinterScreen.timeLeft(0), "0:00")
        XCTAssertEqual(PrinterScreen.timeLeft(1), "0:01", "under a minute is not nothing")
        XCTAssertEqual(PrinterScreen.timeLeft(7 * 60), "0:07")
        XCTAssertEqual(PrinterScreen.timeLeft(108 * 60), "1:48")
        XCTAssertEqual(PrinterScreen.timeLeft((26 * 60 + 5) * 60), "26:05")
        XCTAssertEqual(PrinterScreen.timeLeft(-30), "0:00")
        // The sample clock is Monday 12:28 UTC.
        XCTAssertEqual(PrinterScreen.clock(now.addingTimeInterval(108 * 60), now: now, timeZone: utc), "14:16")
        XCTAssertEqual(PrinterScreen.clock(now.addingTimeInterval(26 * 3600), now: now, timeZone: utc), "TUE 14:28")
        XCTAssertEqual(PrinterScreen.clock(now, now: now, timeZone: TimeZone(identifier: "Europe/Amsterdam")!), "13:28")
        XCTAssertEqual(PrinterScreen.unitLetter(0), "A")
        XCTAssertEqual(PrinterScreen.unitLetter(3), "D")
        XCTAssertEqual(PrinterScreen.unitLetter(128), "1")
    }

    func testEveryWayOfNotHearingAPrinterSaysWhatToDo() {
        func words(_ link: PrinterStatus.Link) -> PrinterScreen.LinkWords {
            PrinterScreen.linkWords(S.printer(.unknown, link: link) { $0.updatedAt = nil }, timeZone: utc)
        }
        XCTAssertEqual(words(.connecting), PrinterScreen.LinkWords(head: "Connecting", text: "Looking for the printer on the network."))
        XCTAssertTrue(words(.silent).text.contains("LAN Only"))
        XCTAssertTrue(words(.silent).text.contains("Developer Mode"))
        XCTAssertEqual(words(.offline(.accessDenied)).command, "glancectl printer add")
        XCTAssertEqual(words(.offline(.certificateChanged)).command, "glancectl printer add")
        // A printer never heard from: the step-by-step test says where it stops.
        XCTAssertEqual(words(.offline(.unreachable)).head, "Offline")
        XCTAssertEqual(words(.offline(.unreachable)).command, "glancectl printer test")
        XCTAssertEqual(words(.offline(.other("TLS handshake failed"))).text, "TLS handshake failed.")
        // One that was there a while ago: when, and nothing to run.
        let seen = PrinterScreen.linkWords(S.printer(.printing, link: .offline(.unreachable)) { $0.updatedAt = self.now }, timeZone: utc)
        XCTAssertTrue(seen.text.hasSuffix("Last heard 12:28."), seen.text)
        XCTAssertNil(seen.command)
    }

    func testThePageIsInTheCatalogAndEveryGalleryStateDraws() throws {
        let factory = try XCTUnwrap(ScreenCatalog.factory("printer"))
        XCTAssertEqual(factory.make(ScreenEnvironment.sample()).id, "printer")
        let ids = ScreensGallery.printerGallery.map(\.id)
        for id in [
            "printer", "printer-prepare", "printer-paused", "printer-done", "printer-failed", "printer-stopped", "printer-idle",
            "printer-no-ams", "printer-offline", "printer-code", "printer-untrusted", "printer-silent", "printer-connecting", "printer-two", "printer-none",
        ] {
            XCTAssertTrue(ids.contains(id), id)
        }
        XCTAssertEqual(Set(ids).count, ids.count)
        var frames: [String: [UInt32]] = [:]
        for entry in ScreensGallery.printerGallery {
            frames[entry.id] = picture(entry.make())
        }
        // Each state is its own picture.
        XCTAssertEqual(Set(frames.values).count, frames.count)
        // The other themes colour the same page.
        for theme in [Theme.amber, Theme.matrix] {
            let canvas = Canvas(width: Display.width, height: Display.height)
            ScreensGallery.printerGallery[0].make().draw(canvas, RenderContext(time: 1, date: now, theme: theme))
            XCTAssertNotEqual(canvas.bitmap.pixels, frames["printer"])
        }
    }

    func testOddDataDoesNotBreakThePage() {
        // What a firmware change or a half-merged report could produce.
        let odd: [(inout PrinterStatus) -> Void] = [
            { $0.progress = nil; $0.secondsLeft = nil; $0.layer = nil; $0.totalLayers = nil; $0.file = nil; $0.stage = nil },
            { $0.nozzles = []; $0.bed = nil; $0.chamber = nil; $0.slots = [] },
            { $0.progress = 7; $0.layer = 99999; $0.totalLayers = 3; $0.secondsLeft = 999 * 3600 },
            { $0.file = String(repeating: "Wide name ", count: 30); $0.stage = String(repeating: "W", count: 80); $0.name = String(repeating: "M", count: 40) },
            { $0.nozzles = [.init(-40, target: 9999), .init(300, target: 300), .init(1)]; $0.activeNozzle = 7 },
            { $0.slots = (0..<40).map { .init(unit: $0 / 4, index: $0 % 4, color: Color(0x123456), material: "PA6-CF-LONG") } },
            { $0.slots = [.init(unit: 200, index: 9, color: nil, material: "", active: true)] },
            { $0.error = .init(code: String(repeating: "HMS_", count: 30), part: String(repeating: "P", count: 60), severity: "strange") },
            { $0.updatedAt = Date.distantPast; $0.endedAt = Date.distantFuture },
        ]
        // One phase per way the page lays itself out, and every third time a
        // printer that cannot be heard.
        let phases: [PrinterStatus.Phase] = [.printing, .paused, .preparing, .failed, .finished, .idle]
        var n = 0
        for phase in phases {
            for change in odd {
                n += 1
                let link = n % 3 == 0 ? PrinterStatus.Link.offline(.other(String(repeating: "why ", count: 40))) : (n % 7 == 0 ? .silent : .online)
                let screen = PrinterScreen(source: S([S.printer(phase, link: link, change), S.printer(.idle, name: "Other")]))
                _ = picture(screen)
            }
        }
    }
}
