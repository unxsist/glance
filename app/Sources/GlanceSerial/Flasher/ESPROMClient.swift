import Foundation

/// Request/response over an `ESPLink`: frames commands, collects SLIP packets
/// from the link's receive callback and waits (blocking) for the matching
/// response. One command at a time; call from a background thread.
final class ESPROMClient {
    let link: ESPLink
    var trace: ((String) -> Void)?

    private let condition = NSCondition()
    private var decoder = SLIPDecoder()
    private var packets: [Data] = []
    private var closedError: Error??
    private var cancelled = false

    init(link: ESPLink) {
        self.link = link
        link.onReceive = { [weak self] data in self?.received(data) }
        link.onClose = { [weak self] error in
            guard let self else { return }
            condition.lock()
            closedError = .some(error)
            condition.broadcast()
            condition.unlock()
        }
    }

    func detach() {
        link.onReceive = nil
        link.onClose = nil
    }

    func cancel() {
        condition.lock()
        cancelled = true
        condition.broadcast()
        condition.unlock()
    }

    private func received(_ data: Data) {
        condition.lock()
        for event in decoder.feed(data) {
            switch event {
            case let .packet(packet): packets.append(packet)
            case .badEscape: trace?("dropped a packet with a bad SLIP escape")
            }
        }
        condition.broadcast()
        condition.unlock()
    }

    /// Bytes received outside SLIP packets since the last `flushInput`, e.g.
    /// the ROM's boot message.
    var noise: String {
        condition.lock()
        defer { condition.unlock() }
        return String(decoding: decoder.noise, as: UTF8.self)
    }

    /// Forgets everything received so far.
    func flushInput() {
        link.discardInput()
        condition.lock()
        packets.removeAll()
        decoder.reset()
        condition.unlock()
    }

    func send(_ request: ESPRequest) {
        if let trace {
            let name = ESPCommand.name(of: request.opcode)
            trace("> \(name) len=\(request.data.count) chk=\(String(format: "0x%02x", request.checksum))")
        }
        link.write(SLIP.encode(request.encoded()))
    }

    /// Waits for the next packet. Nil on timeout.
    private func nextPacket(deadline: Date) throws -> Data? {
        condition.lock()
        defer { condition.unlock() }
        while packets.isEmpty {
            if cancelled { throw FlashError.cancelled }
            if let closed = closedError { throw FlashError.disconnected(closed.map { "\($0)" }) }
            if !condition.wait(until: deadline) { return packets.isEmpty ? nil : packets.removeFirst() }
        }
        return packets.removeFirst()
    }

    /// Sends a command and waits for the response with the same opcode.
    /// Responses to other commands (late replies, extra SYNC replies) are
    /// skipped, as esptool does.
    func command(_ request: ESPRequest, timeout: TimeInterval) throws -> ESPResponse {
        send(request)
        return try awaitResponse(to: request.opcode, timeout: timeout)
    }

    func awaitResponse(to opcode: UInt8?, timeout: TimeInterval) throws -> ESPResponse {
        let deadline = Date().addingTimeInterval(timeout)
        let name = opcode.map { ESPCommand.name(of: $0) } ?? "response"
        for _ in 0..<100 {
            guard let packet = try nextPacket(deadline: deadline) else { throw FlashError.timeout(command: name) }
            guard let response = ESPResponse.decode(packet) else {
                trace?("< ignored non-response packet (\(packet.count) bytes)")
                continue
            }
            trace?("< \(ESPCommand.name(of: response.opcode)) value=\(String(format: "0x%08x", response.value)) len=\(response.data.count)")
            if opcode == nil || response.opcode == opcode { return response }
        }
        throw FlashError.badResponse(command: name, detail: "no matching response among 100 packets")
    }

    /// Sends a command and checks the status bytes. Returns the response
    /// value and the `responseDataLength` bytes before the status.
    @discardableResult
    func check(_ request: ESPRequest, responseDataLength: Int = 0, timeout: TimeInterval) throws -> (value: UInt32, data: Data) {
        let response = try command(request, timeout: timeout)
        let name = ESPCommand.name(of: request.opcode)
        let data = [UInt8](response.data)
        // As in esptool: the two status bytes follow the expected data.
        guard data.count >= responseDataLength + 2 else {
            if let status = data.first, status != 0, data.count >= 2 {
                throw FlashError.rom(ESPROMError(command: name, status: status, code: data[1]))
            }
            throw FlashError.badResponse(command: name, detail: "only \(data.count) bytes of status")
        }
        let status = data[responseDataLength], code = data[responseDataLength + 1]
        if status != 0 { throw FlashError.rom(ESPROMError(command: name, status: status, code: code)) }
        return (response.value, Data(data[0..<responseDataLength]))
    }

    func readRegister(_ address: UInt32, timeout: TimeInterval) throws -> UInt32 {
        try check(ESPRequest(.readReg, data: ESPROM.words(address)), timeout: timeout).value
    }
}
