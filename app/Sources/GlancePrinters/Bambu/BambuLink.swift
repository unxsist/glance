import Foundation
import GlanceControl
import GlanceScreens

/// The connection to one Bambu Lab printer on the local network.
///
/// The printer runs its own MQTT broker on TCP 8883 with TLS. The link logs
/// in as `bblp` with the access code from the printer's screen, subscribes
/// to `device/<serial>/report`, asks once for the full status, and from
/// then on only listens. It never sends anything that changes the printer.
/// When the connection drops it tries again with a growing pause.
///
/// One thread per printer; `status` can be read from any thread.
public final class BambuLink: @unchecked Sendable {
    public struct Options: Sendable {
        /// Seconds between attempts after the 1st, 2nd, ... failure in a row.
        public var retryDelays: [Double] = [1, 2, 4, 8, 15, 30]
        /// The pause after the printer refused the access code or showed
        /// another certificate: neither mends itself, and a printer should
        /// not be pestered with logins it will refuse.
        public var refusedDelay = 60.0
        /// A connection that has delivered no report after this long is
        /// shown as connected but silent.
        public var silentAfter = 15.0
        /// How long a dropped connection may take to come back before the
        /// printer is shown as offline.
        public var offlineGrace = 10.0
        public var keepAlive = 30
        public var connectTimeout = 8.0
        /// Opens the TLS connection; tests may replace it.
        public var dial: @Sendable (TLSTarget) throws -> SecureStream = { try TLS.connect($0) }
        public var now: @Sendable () -> Date = { Date() }
        public init() {}
    }

    /// The one request this link ever publishes: "send the full status".
    /// Documented in OpenBambuAPI's mqtt.md as `pushing.pushall`.
    public static let fullStatusRequest = #"{"pushing": {"sequence_id": "0", "command": "pushall", "version": 1, "push_target": 1}}"#

    public let settings: PrinterSettings
    private let options: Options
    private let log: (@Sendable (String) -> Void)?
    private let lock = NSLock()
    // Under `lock`.
    private var model = BambuPrinter()
    private var link = PrinterStatus.Link.connecting
    private var stopped = false
    private var thread: Thread?
    private var wake = DispatchSemaphore(value: 0)
    private var connections = 0
    private var messages = 0
    private var lastFault: String?

    public init(settings: PrinterSettings, options: Options = Options(), log: (@Sendable (String) -> Void)? = nil) {
        self.settings = settings
        self.options = options
        self.log = log
    }

    /// What the page shows for this printer, as of now.
    public var status: PrinterStatus {
        lock.lock()
        defer { lock.unlock() }
        var s = model.status(id: settings.id, name: settings.name)
        s.link = link
        return s
    }

    /// Counters for diagnostics: connections made, messages received, and
    /// the last failure in words.
    public var diagnostics: (connections: Int, messages: Int, lastFault: String?) {
        lock.lock()
        defer { lock.unlock() }
        return (connections, messages, lastFault)
    }

    /// The merged report as the printer sent it (for `glancectl printer test --dump`).
    public var mergedReport: JSONValue {
        lock.lock()
        defer { lock.unlock() }
        return model.print
    }

    public func start() {
        lock.lock()
        defer { lock.unlock() }
        guard thread == nil, !stopped else { return }
        let t = Thread { [weak self] in self?.run() }
        t.name = "glance.printer." + settings.id
        thread = t
        t.start()
    }

    /// Stops listening. The thread ends within a second.
    public func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
        wake.signal()
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    // MARK: The loop

    private func run() {
        var failures = 0
        var lastOnline: Date?
        while !isStopped {
            let pause: Double
            do {
                try session {
                    lastOnline = self.options.now()
                    failures = 0
                }
                // Came back without an error: asked to stop.
                return
            } catch {
                let (fault, words, refused) = BambuLink.classify(error)
                failures += 1
                pause = refused ? options.refusedDelay : options.retryDelays[min(failures, options.retryDelays.count) - 1]
                lock.lock()
                let changed = lastFault != words
                lastFault = words
                // A short drop is not worth alarming anyone: the last state
                // stays up through the grace period.
                let recent = lastOnline.map { options.now().timeIntervalSince($0) < options.offlineGrace } ?? false
                if refused || !recent { link = .offline(fault) }
                lock.unlock()
                if changed { log?("printer \(settings.name): \(words); trying again in \(Int(pause)) s") }
            }
            if isStopped { return }
            _ = wake.wait(timeout: .now() + pause)
        }
    }

    /// One connection, from dialling to the day it breaks. Returns only
    /// when the link is stopped; every other ending is thrown.
    private func session(onReport: () -> Void) throws {
        guard let pin = settings.pin, !pin.isEmpty else { throw LinkError.noPin }
        let code = settings.resolveAccessCode()
        guard !code.isEmpty else { throw LinkError.noCode }

        var target = TLSTarget(host: settings.host, port: settings.port, serverName: settings.serial, pin: pin)
        target.connectTimeout = options.connectTimeout
        let stream = try options.dial(target)
        let mqtt = MQTTSession(stream: stream, keepAlive: options.keepAlive)
        defer { mqtt.disconnect() }
        do {
            try mqtt.connect(clientID: "glance-" + BambuLink.randomHex(8), username: "bblp", password: code, timeout: options.connectTimeout)
        } catch StreamError.closed {
            throw LinkError.closedAtLogin
        }
        do {
            try mqtt.subscribe("device/\(settings.serial)/report", timeout: options.connectTimeout)
        } catch StreamError.closed {
            throw LinkError.closedAtSubscribe
        }
        // Once per connection. The P1 series sends only changes after this
        // and should not be asked more often than every five minutes.
        try mqtt.publish("device/\(settings.serial)/request", Array(BambuLink.fullStatusRequest.utf8))
        lock.lock()
        connections += 1
        // Reachable again; "online" waits for the first report.
        if case .offline = link { link = .connecting }
        lock.unlock()
        log?("printer \(settings.name): connected to \(settings.host)")

        let since = options.now()
        var heard = false
        let topic = "device/\(settings.serial)/report"
        while !isStopped {
            if let message = try mqtt.receive(timeout: 0.5) {
                lock.lock()
                messages += 1
                let wasStatus = message.topic == topic && model.apply(Data(message.payload), at: options.now())
                if wasStatus {
                    link = .online
                    lastFault = nil
                }
                lock.unlock()
                if wasStatus {
                    if !heard { log?("printer \(settings.name): first report, \(message.payload.count) bytes") }
                    heard = true
                    onReport()
                }
            } else if !heard, options.now().timeIntervalSince(since) > options.silentAfter {
                lock.lock()
                if link != .silent {
                    link = .silent
                    lastFault = "connected, but no report arrived"
                }
                lock.unlock()
            }
        }
    }

    // MARK: Faults

    enum LinkError: Error {
        case noPin
        case noCode
        case closedAtLogin
        case closedAtSubscribe
    }

    /// What to show, what to log, and whether retrying soon is pointless.
    static func classify(_ error: Error) -> (PrinterStatus.LinkFault, String, Bool) {
        switch error {
        case LinkError.noPin:
            return (.certificateChanged, "no certificate is remembered for it; run glancectl printer add", true)
        case LinkError.noCode:
            return (.accessDenied, "its access code file is missing or empty; run glancectl printer add", true)
        case LinkError.closedAtLogin:
            return (.other("The printer closed the connection at login: check the access code"), "the printer closed the connection at login (wrong access code?)", true)
        case LinkError.closedAtSubscribe:
            return (.other("The printer closed the connection at subscribe: check the serial number"), "the printer closed the connection at subscribe (wrong serial number?)", true)
        case StreamError.certificateChanged(let expected, let found):
            return (.certificateChanged, "its certificate is not the remembered one (expected \(expected), found \(found))", true)
        case StreamError.unreachable(let why):
            return (.unreachable, "no answer at its address (\(why))", false)
        case StreamError.handshake(let why):
            return (.other("TLS handshake failed"), "TLS handshake failed: \(why)", false)
        case StreamError.unsupported:
            return (.other("Printers need TLS, which Glance has not got on this system yet"), "no TLS on this system", true)
        case MQTTError.refused(let code) where code == MQTTPacket.badUserOrPassword || code == MQTTPacket.notAuthorized:
            return (.accessDenied, "the printer refused the access code (MQTT return code \(code))", true)
        case MQTTError.refused(let code):
            return (.other("The printer refused the connection (code \(code))"), "the printer refused the connection (MQTT return code \(code))", true)
        case MQTTError.subscriptionRefused:
            return (.other("The printer refused the subscription: check the serial number"), "the printer refused the subscription (wrong serial number?)", true)
        case StreamError.closed:
            return (.unreachable, "the printer closed the connection", false)
        case MQTTError.silent:
            return (.unreachable, "the connection went silent", false)
        default:
            return (.other("Connection lost"), "connection lost: \(error)", false)
        }
    }

    static func randomHex(_ bytes: Int) -> String {
        (0..<bytes).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }
}
