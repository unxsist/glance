import Foundation

/// One MQTT 3.1.1 conversation over a byte stream: log in, subscribe,
/// publish, and hand out the messages that arrive, pinging in between.
/// Blocking, for one thread; every wait has a deadline.
public final class MQTTSession {
    public struct Message: Equatable, Sendable {
        public var topic: String
        public var payload: [UInt8]
    }

    private let stream: ByteStream
    /// Seconds. The broker drops a client it has not heard from for one
    /// and a half times this.
    public let keepAlive: Int
    private let clock: () -> Double
    private var decoder = MQTTDecoder()
    private var inbox: [Message] = []
    private var lastSent = 0.0
    private var lastHeard = 0.0
    private var nextPacketID: UInt16 = 1
    /// Bytes received so far (for diagnostics).
    public private(set) var bytesReceived = 0

    public init(stream: ByteStream, keepAlive: Int = 30, clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.stream = stream
        self.keepAlive = max(2, keepAlive)
        self.clock = clock
        lastSent = clock()
        lastHeard = clock()
    }

    /// Sends CONNECT and waits for the answer.
    /// - Throws: `MQTTError.refused` with the broker's return code (4 and
    ///   5 mean the user or password was not accepted).
    public func connect(clientID: String, username: String?, password: String?, timeout: Double = 10) throws {
        try send(.connect(.init(clientID: clientID, username: username, password: password, keepAlive: UInt16(keepAlive))))
        let answer = try expect(timeout: timeout, what: "CONNECT") { packet -> UInt8? in
            if case .connack(_, let code) = packet { return code }
            return nil
        }
        if answer != MQTTPacket.accepted { throw MQTTError.refused(answer) }
    }

    /// Subscribes at quality 0 and waits for the acknowledgement.
    public func subscribe(_ topic: String, timeout: Double = 10) throws {
        let id = nextPacketID
        nextPacketID = nextPacketID == UInt16.max ? 1 : nextPacketID + 1
        try send(.subscribe(packetID: id, topics: [.init(topic, qos: 0)]))
        let codes = try expect(timeout: timeout, what: "SUBSCRIBE") { packet -> [UInt8]? in
            if case .suback(let got, let codes) = packet, got == id { return codes }
            return nil
        }
        if codes.isEmpty || codes.contains(MQTTPacket.subscriptionFailed) { throw MQTTError.subscriptionRefused }
    }

    /// Publishes at quality 0 (sent once, not acknowledged).
    public func publish(_ topic: String, _ payload: [UInt8]) throws {
        try send(.publish(.init(topic: topic, payload: payload)))
    }

    /// The next message, waiting at most `timeout` seconds; nil when none
    /// came. Keeps the connection alive while it waits.
    /// - Throws: `MQTTError.silent` when the broker has said nothing, not
    ///   even an answer to a ping, for one and a half keep-alives.
    public func receive(timeout: Double) throws -> Message? {
        let deadline = clock() + timeout
        while true {
            if !inbox.isEmpty { return inbox.removeFirst() }
            let now = clock()
            if now - lastSent >= Double(keepAlive) / 2 { try send(.pingreq) }
            if now - lastHeard > Double(keepAlive) * 1.5 { throw MQTTError.silent }
            let left = deadline - now
            if left <= 0 { return nil }
            _ = try pull(timeout: min(left, 1))
        }
    }

    /// Says goodbye and closes the stream.
    public func disconnect() {
        try? stream.write(MQTTPacket.disconnect.encoded(), timeout: 1)
        stream.close()
    }

    // MARK: Plumbing

    private func send(_ packet: MQTTPacket) throws {
        try stream.write(packet.encoded(), timeout: 10)
        lastSent = clock()
    }

    /// Reads once and sorts what arrived: messages go to the inbox,
    /// everything else is returned for whoever is waiting on an answer.
    private func pull(timeout: Double) throws -> [MQTTPacket] {
        let bytes = try stream.read(max: 65536, timeout: timeout)
        guard !bytes.isEmpty else { return [] }
        bytesReceived += bytes.count
        lastHeard = clock()
        decoder.feed(bytes)
        var others: [MQTTPacket] = []
        while let packet = try decoder.next() {
            if case .publish(let p) = packet {
                inbox.append(Message(topic: p.topic, payload: p.payload))
                // Asked for quality 0, but acknowledge a broker that sends 1 anyway.
                if p.qos == 1, let id = p.packetID { try send(.puback(packetID: id)) }
            } else {
                others.append(packet)
            }
        }
        return others
    }

    private func expect<T>(timeout: Double, what: String, _ match: (MQTTPacket) -> T?) throws -> T {
        let deadline = clock() + timeout
        while true {
            let left = deadline - clock()
            guard left > 0 else { throw MQTTError.timedOut(what) }
            for packet in try pull(timeout: min(left, 1)) {
                if let hit = match(packet) { return hit }
            }
        }
    }
}
