import Foundation
import GlanceControl
import GlanceScreens

/// One connection to a printer, made by hand and told step by step: what
/// `glancectl printer add` and `glancectl printer test` run. It does what
/// the engine's link does (log in, subscribe, ask once for the full
/// status, listen) and nothing more; it never sends anything that changes
/// the printer.
public enum BambuProbe {
    public enum Step: String, Sendable {
        /// A TCP connection to the address.
        case reach
        /// The TLS handshake.
        case handshake
        /// The certificate is the remembered one.
        case certificate
        /// The printer accepted the access code.
        case login
        /// The printer accepted the subscription to its report topic.
        case subscribe
        /// A status report arrived.
        case report
    }

    public struct Outcome: Sendable {
        /// The steps that went well, in order.
        public var passed: [Step] = []
        /// The step that did not, when one did not.
        public var failed: Step?
        /// Why, in the words of whatever failed.
        public var reason: String?
        /// The fingerprint of the certificate the printer showed.
        public var fingerprint: String?
        /// Seconds from the status request to the first report.
        public var firstReportAfter: Double?
        public var reports = 0
        public var bytes = 0
        /// Topics of messages that were not status reports.
        public var otherMessages = 0
        /// Everything the printer reported, merged.
        public var report: JSONValue = .object([:])
        /// What the page would show.
        public var status: PrinterStatus?

        public var succeeded: Bool { failed == nil }
    }

    /// - Parameters:
    ///   - pin: the remembered fingerprint, or nil at setup, when any
    ///     certificate is accepted and its fingerprint reported.
    ///   - wait: how long to wait for the first report.
    ///   - settle: how long to keep listening after it, so a printer that
    ///     sends its status in pieces is seen whole.
    public static func run(
        settings: PrinterSettings, code: String, pin: String?, wait: Double = 10, settle: Double = 1.5,
        dial: (TLSTarget) throws -> SecureStream = { try TLS.connect($0) }
    ) -> Outcome {
        var out = Outcome()
        var target = TLSTarget(host: settings.host, port: settings.port, serverName: settings.serial, pin: pin)
        target.connectTimeout = 8
        let stream: SecureStream
        do {
            stream = try dial(target)
        } catch StreamError.unreachable(let why) {
            return fail(&out, .reach, why)
        } catch StreamError.certificateChanged(_, let found) {
            out.passed = [.reach, .handshake]
            out.fingerprint = found
            return fail(&out, .certificate, "the printer showed \(found), not the remembered certificate")
        } catch {
            out.passed = [.reach]
            return fail(&out, .handshake, "\(error)")
        }
        out.passed = [.reach, .handshake, .certificate]
        out.fingerprint = stream.peerFingerprint

        let mqtt = MQTTSession(stream: stream, keepAlive: 30)
        defer { mqtt.disconnect() }
        do {
            try mqtt.connect(clientID: "glance-" + BambuLink.randomHex(8), username: "bblp", password: code, timeout: 8)
        } catch MQTTError.refused(let code) {
            return fail(&out, .login, "the printer refused the access code (MQTT return code \(code))")
        } catch StreamError.closed {
            return fail(&out, .login, "the printer closed the connection at login")
        } catch {
            return fail(&out, .login, "\(error)")
        }
        out.passed.append(.login)

        let topic = "device/\(settings.serial)/report"
        do {
            try mqtt.subscribe(topic, timeout: 8)
        } catch MQTTError.subscriptionRefused {
            return fail(&out, .subscribe, "the printer refused the subscription to \(topic)")
        } catch StreamError.closed {
            return fail(&out, .subscribe, "the printer closed the connection at the subscription to \(topic)")
        } catch {
            return fail(&out, .subscribe, "\(error)")
        }
        out.passed.append(.subscribe)

        var model = BambuPrinter()
        let asked = Date()
        var until = asked.addingTimeInterval(wait)
        do {
            try mqtt.publish("device/\(settings.serial)/request", Array(BambuLink.fullStatusRequest.utf8))
            while Date() < until {
                guard let message = try mqtt.receive(timeout: min(0.25, max(0.01, until.timeIntervalSinceNow))) else { continue }
                out.bytes += message.payload.count
                guard message.topic == topic, model.apply(Data(message.payload), at: Date()) else {
                    out.otherMessages += 1
                    continue
                }
                out.reports += 1
                if out.firstReportAfter == nil {
                    out.firstReportAfter = Date().timeIntervalSince(asked)
                    until = Date().addingTimeInterval(settle)
                }
            }
        } catch {
            if out.reports == 0 { return fail(&out, .report, "\(error)") }
        }
        guard out.reports > 0 else {
            return fail(&out, .report, "connected and subscribed, but no status report arrived in \(Int(wait)) s")
        }
        out.passed.append(.report)
        out.report = model.print
        out.status = model.status(id: settings.id, name: settings.name)
        out.status?.link = .online
        return out
    }

    private static func fail(_ out: inout Outcome, _ step: Step, _ reason: String) -> Outcome {
        out.failed = step
        out.reason = reason
        return out
    }

    /// What to try, for the step that failed.
    public static func advice(for step: Step, settings: PrinterSettings) -> String {
        switch step {
        case .reach:
            return "Is the printer on, and on the same network as this computer? Its address is on its screen in the network settings; check it against \(settings.host)."
        case .handshake:
            return "Something answered at \(settings.host):\(settings.port), but not the way a Bambu Lab printer does. Check the address."
        case .certificate:
            return "This is not the certificate Glance remembered for this printer. If the printer was reset or replaced, run `glancectl printer add` again; if not, something else is answering at its address."
        case .login:
            return "Check the access code on the printer's screen (8 characters; it changes when you refresh it there) and run `glancectl printer add` again."
        case .subscribe:
            return "Check the serial number: the printer only lets you listen to its own. It is in the printer's settings on its screen and on the Device page of Bambu Studio; `glancectl printer find` reads it off the network."
        case .report:
            return "The printer let Glance in but tells it nothing. On current firmware reading needs no setting, but if this stays: turn on LAN Only mode on the printer and then Developer Mode (that disconnects it from the Bambu cloud and the Handy app)."
        }
    }

    /// One line on what a printer is doing, for a terminal.
    public static func summary(_ s: PrinterStatus) -> String {
        var parts: [String] = []
        switch s.phase {
        case .printing, .paused, .preparing:
            var words = s.phase == .preparing ? (s.stage ?? "getting ready").lowercased() : s.phase.rawValue
            if s.phase == .paused, let stage = s.stage, stage != "Paused" { words += " (\(stage.lowercased()))" }
            parts.append(words)
            if let file = s.file { parts.append("\"\(file)\"") }
            if let p = s.progress { parts.append("\(Int((p * 100).rounded()))%") }
            if let layer = s.layer, let total = s.totalLayers { parts.append("layer \(layer)/\(total)") }
            if let left = s.secondsLeft, left > 0 { parts.append("\((left + 59) / 60) min left") }
        case .finished: parts.append("finished" + (s.file.map { " \"\($0)\"" } ?? ""))
        case .failed: parts.append("failed" + (s.error.map { " (\($0.code))" } ?? ""))
        case .cancelled: parts.append("stopped by the user")
        case .idle: parts.append("idle")
        case .unknown: parts.append("in a state this version has no name for")
        }
        if let nozzle = s.hotend { parts.append("nozzle \(Int(nozzle.current.rounded())) C") }
        if let bed = s.bed { parts.append("bed \(Int(bed.current.rounded())) C") }
        if let chamber = s.chamber { parts.append("chamber \(Int(chamber.current.rounded())) C") }
        let spools = s.slots.filter { !$0.isEmpty }.count
        if !s.slots.isEmpty { parts.append("\(spools) of \(s.slots.count) filament slots filled") }
        if let error = s.error, s.phase != .failed { parts.append("health code \(error.code)") }
        return parts.joined(separator: ", ")
    }

    // MARK: A report fit to share

    /// Keys whose values name the owner, the job or the network.
    static let personalKeys: Set<String> = [
        "sn", "ip", "mask", "bssid", "ssid", "subtask_name", "gcode_file", "file", "url", "rtsp_url", "user_id", "nickname",
        "subtask_id", "task_id", "project_id", "profile_id", "job_id", "design_id", "model_id", "tutk_server", "name", "dev_id",
    ]

    /// The report with everything that names the owner, the job or the
    /// network replaced by a placeholder of the same kind, so it can be
    /// sent to someone to look at. The structure and every status value stay.
    public static func redacted(_ report: JSONValue) -> JSONValue {
        switch report {
        case .object(let o):
            var out: [String: JSONValue] = [:]
            for (key, value) in o {
                if personalKeys.contains(key.lowercased()) {
                    switch value {
                    case .string(let s): out[key] = .string(s.isEmpty ? "" : "(removed)")
                    case .number: out[key] = .number(0)
                    case .object, .array: out[key] = redacted(value)
                    default: out[key] = value
                    }
                } else {
                    out[key] = redacted(value)
                }
            }
            return .object(out)
        case .array(let a):
            return .array(a.map { redacted($0) })
        default:
            return report
        }
    }
}
