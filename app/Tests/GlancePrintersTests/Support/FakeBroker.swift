import Foundation
import GlanceControl

@testable import GlancePrinters

#if !os(Windows)
/// A stand-in for the MQTT broker inside a Bambu Lab printer, as the
/// community documentation describes it: TLS with a certificate no public
/// authority knows, user `bblp`, the access code as password, reports on
/// `device/<serial>/report`, and the full status sent when `pushall` is
/// asked for on `device/<serial>/request`.
///
/// It replays what a test gives it and writes down everything a client
/// does, so a test can show what Glance sent and, as important, what it
/// did not.
final class FakeBroker: @unchecked Sendable {
    enum LoginAnswer {
        /// Accepts `bblp` with the right access code, else return code 5.
        case checkCode
        /// Answers CONNECT with this return code and closes.
        case refuse(UInt8)
        /// Closes without an answer.
        case hangUp
    }

    enum SubscribeAnswer {
        /// Grants the printer's own report topic; closes on any other
        /// (what printers are reported to do for a wrong serial number).
        case checkTopic
        case refuse
    }

    /// One thing a client did, in the order it happened.
    enum Event: Equatable {
        case login(user: String?, password: String?, clientID: String, keepAlive: Int, cleanSession: Bool)
        case subscribe(String)
        case publish(topic: String, payload: String)
        case ping
        case goodbye
    }

    let serial: String
    let accessCode: String
    let certificate: TestCertificate
    private var server: TestTLSServer!

    private let lock = NSLock()
    // All under `lock`.
    private var login = LoginAnswer.checkCode
    private var subscription = SubscribeAnswer.checkTopic
    private var fullStatus: [String] = []
    private var pingsAnswered = true
    private var clients: [Client] = []
    private var log: [Event] = []
    private var bytes = 0
    private var stopped = false

    private final class Client {
        var subscribed = false
        var outbox: [[UInt8]] = []
        var dropped = false
    }

    init(certificate: TestCertificate, serial: String = "01S00A000000000", accessCode: String = "12345678") throws {
        self.certificate = certificate
        self.serial = serial
        self.accessCode = accessCode
        server = try TestTLSServer(certificate: certificate) { [weak self] stream in self?.serve(stream) }
    }

    deinit { server?.stop() }

    var port: Int { server.port }
    var reportTopic: String { "device/\(serial)/report" }
    var requestTopic: String { "device/\(serial)/request" }

    // MARK: Behaviour

    func answerLogin(_ answer: LoginAnswer) { locked { login = answer } }
    func answerSubscribe(_ answer: SubscribeAnswer) { locked { subscription = answer } }
    func answerPings(_ yes: Bool) { locked { pingsAnswered = yes } }

    /// The reports sent, in order, whenever a client asks for the full status.
    func onFullStatusRequest(send reports: [String]) { locked { fullStatus = reports } }

    /// Publishes a report to every subscribed client now.
    func push(_ report: String, topic: String? = nil) {
        let packet = MQTTPacket.publish(.init(topic: topic ?? reportTopic, payload: Array(report.utf8))).encoded()
        locked { for client in clients where client.subscribed { client.outbox.append(packet) } }
    }

    /// Closes every connection, as a printer that reboots or drops off Wi-Fi does.
    func dropClients() { locked { for client in clients { client.dropped = true } } }

    /// Stops listening and closes every connection.
    func stop() {
        locked {
            stopped = true
            for client in clients { client.dropped = true }
        }
        server.stop()
    }

    // MARK: The record

    var events: [Event] { locked { log } }
    /// Bytes received inside TLS, from every client together.
    var applicationBytes: Int { locked { bytes } }
    /// TCP connections, whether or not TLS completed.
    var accepted: Int { server.accepted }
    var handshakes: Int { server.handshakes }
    var subscribers: Int { locked { clients.filter { $0.subscribed }.count } }

    var logins: [Event] { events.filter { if case .login = $0 { return true } else { return false } } }
    var subscriptions: [String] { events.compactMap { if case .subscribe(let topic) = $0 { return topic } else { return nil } } }
    var requests: [(topic: String, payload: String)] {
        events.compactMap { if case .publish(let topic, let payload) = $0 { return (topic, payload) } else { return nil } }
    }
    var pings: Int { events.filter { $0 == .ping }.count }

    // MARK: One connection

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func serve(_ stream: ByteStream) {
        let client = Client()
        locked { clients.append(client) }
        defer { locked { clients.removeAll { $0 === client } } }
        var decoder = MQTTDecoder()
        func send(_ packet: MQTTPacket) -> Bool { (try? stream.write(packet.encoded(), timeout: 5)) != nil }

        while !locked({ stopped || client.dropped }) {
            // Short waits: reading and writing share this thread, and
            // pushed reports should leave promptly.
            guard let read = try? stream.read(max: 65536, timeout: 0.01) else { return }
            if !read.isEmpty {
                locked { bytes += read.count }
                decoder.feed(read)
            }
            while true {
                guard let next = try? decoder.next() else { break }
                switch next {
                case .connect(let c):
                    let answer = locked { () -> LoginAnswer in
                        log.append(.login(user: c.username, password: c.password, clientID: c.clientID, keepAlive: Int(c.keepAlive), cleanSession: c.cleanSession))
                        return login
                    }
                    switch answer {
                    case .hangUp:
                        return
                    case .refuse(let code):
                        _ = send(.connack(sessionPresent: false, code: code))
                        return
                    case .checkCode:
                        let right = c.username == "bblp" && c.password == accessCode
                        guard send(.connack(sessionPresent: false, code: right ? MQTTPacket.accepted : MQTTPacket.notAuthorized)), right else { return }
                    }
                case .subscribe(let id, let topics):
                    let answer = locked { () -> SubscribeAnswer in
                        for topic in topics { log.append(.subscribe(topic.topic)) }
                        return subscription
                    }
                    switch answer {
                    case .refuse:
                        guard send(.suback(packetID: id, codes: topics.map { _ in MQTTPacket.subscriptionFailed })) else { return }
                    case .checkTopic:
                        guard topics.allSatisfy({ $0.topic == reportTopic }) else { return }
                        guard send(.suback(packetID: id, codes: topics.map { _ in 0 })) else { return }
                        locked { client.subscribed = true }
                    }
                case .publish(let p):
                    let text = String(decoding: p.payload, as: UTF8.self)
                    locked { log.append(.publish(topic: p.topic, payload: text)) }
                    let asksForAll = (try? JSONValue.parse(text))?["pushing"]?["command"]?.string == "pushall"
                    if p.topic == requestTopic, asksForAll {
                        for report in locked({ fullStatus }) {
                            guard send(.publish(.init(topic: reportTopic, payload: Array(report.utf8)))) else { return }
                        }
                    }
                case .pingreq:
                    let answer = locked { () -> Bool in
                        log.append(.ping)
                        return pingsAnswered
                    }
                    if answer, !send(.pingresp) { return }
                case .disconnect:
                    locked { log.append(.goodbye) }
                    return
                default:
                    break
                }
            }
            for packet in locked({ () -> [[UInt8]] in
                defer { client.outbox = [] }
                return client.outbox
            }) {
                guard (try? stream.write(packet, timeout: 5)) != nil else { return }
            }
        }
    }
}

/// Synthetic `push_status` reports. Field names and shapes follow
/// OpenBambuAPI's mqtt.md and what ha-bambulab reads; every value is made
/// up (no real printer's serial number, file names or network).
enum Reports {
    private static let counter = Counter()

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 2000
        func next() -> Int {
            lock.lock()
            defer { lock.unlock() }
            value += 1
            return value
        }
    }

    /// `{"print": {"command": "push_status", "sequence_id": "…", …fields}}`
    static func status(_ fields: [String: Any]) -> String {
        var print = fields
        print["command"] = "push_status"
        print["msg"] = 0
        print["sequence_id"] = String(counter.next())
        let data = try! JSONSerialization.data(withJSONObject: ["print": print], options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    static func tray(_ id: Int, _ material: String, _ color: String, remain: Int = -1) -> [String: Any] {
        [
            "id": String(id), "tray_type": material, "tray_color": color, "remain": remain,
            "tray_sub_brands": material + " Basic", "nozzle_temp_min": "190", "nozzle_temp_max": "230", "tray_info_idx": "GFA00",
        ]
    }

    static func emptyTray(_ id: Int) -> [String: Any] { ["id": String(id)] }

    static func unit(_ id: Int, _ trays: [[String: Any]]) -> [String: Any] {
        ["id": String(id), "humidity": "4", "temp": "24.5", "tray": trays]
    }

    /// The `ams` object: the units, which trays hold a spool, which tray
    /// feeds the nozzle.
    static func ams(_ units: [[String: Any]], trayNow: Int, trayBits: String, unitBits: String) -> [String: Any] {
        [
            "ams": units, "ams_exist_bits": unitBits, "tray_exist_bits": trayBits, "tray_now": String(trayNow),
            "tray_pre": String(trayNow), "tray_tar": String(trayNow), "version": 4,
        ]
    }

    /// Two units: seven spools and one empty slot (unit B, last).
    static let twoUnits: [[String: Any]] = [
        unit(0, [tray(0, "PLA", "00AE42FF", remain: 64), tray(1, "PLA", "101010FF", remain: 12), tray(2, "PETG", "F4F4F0FF", remain: 88), tray(3, "PLA", "FF6A13FF", remain: 41)]),
        unit(1, [tray(0, "PETG", "0A6CF5FF", remain: 73), tray(1, "PLA", "F2D21BFF", remain: 97), tray(2, "TPU", "8E3FD8FF", remain: 55), emptyTray(3)]),
    ]

    /// Everything an X1 sends in one report, mid-print.
    static func full(
        state: String = "RUNNING", percent: Int = 46, layer: Int = 142, of total: Int = 310, minutesLeft: Int = 108,
        stage: Int = 0, nozzle: (Double, Double) = (220, 220), bed: (Double, Double) = (55, 55), chamber: Double = 38,
        ams: [String: Any]? = Reports.ams(Reports.twoUnits, trayNow: 0, trayBits: "7f", unitBits: "3"),
        extra: [String: Any] = [:]
    ) -> String {
        var fields: [String: Any] = [
            "gcode_state": state, "mc_percent": percent, "mc_remaining_time": minutesLeft, "layer_num": layer,
            "total_layer_num": total, "stg_cur": stage, "mc_print_stage": "2", "print_error": 0, "hms": [Any](),
            "subtask_name": "Desk stand, tilted", "gcode_file": "/data/Metadata/plate_1.gcode", "print_type": "local",
            "nozzle_temper": nozzle.0, "nozzle_target_temper": nozzle.1, "bed_temper": bed.0, "bed_target_temper": bed.1,
            "chamber_temper": chamber, "spd_lvl": 2, "spd_mag": 100, "wifi_signal": "-52dBm",
            "nozzle_diameter": "0.4", "nozzle_type": "hardened_steel", "cooling_fan_speed": "15", "home_flag": 0,
            "lights_report": [["node": "chamber_light", "mode": "on"]],
            "vt_tray": ["id": "254", "tray_type": "", "tray_color": "00000000", "remain": 0],
        ]
        if let ams { fields["ams"] = ams }
        for (key, value) in extra { fields[key] = value }
        return status(fields)
    }
}
#endif
