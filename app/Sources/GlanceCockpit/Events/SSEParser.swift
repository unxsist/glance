import Foundation

/// One dispatched Server-Sent Event.
public struct SSEMessage: Equatable, Sendable {
    /// The `event:` field; "message" when the server sent none (OpenCode never does).
    public var event: String
    public var data: String
    public var id: String?

    public init(event: String = "message", data: String, id: String? = nil) {
        self.event = event
        self.data = data
        self.id = id
    }
}

/// Incremental parser for `text/event-stream`, following the WHATWG rules:
/// lines end in LF, CRLF or CR; `:` starts a comment; `data:` lines are
/// joined with LF; a blank line dispatches. Bytes may arrive in any split,
/// including in the middle of a UTF-8 sequence or between CR and LF.
public struct SSEParser: Sendable {
    private var buffer: [UInt8] = []
    private var eventType = ""
    private var dataLines: [String] = []
    private var hasData = false
    private var lastEventID: String?
    private var sawCR = false
    private var atStart = true

    /// Comment lines seen so far (OpenCode sends `: heartbeat` every 15 s).
    public private(set) var commentCount = 0
    /// Last `retry:` value in milliseconds, if the server sent one.
    public private(set) var retryMilliseconds: Int?

    public init() {}

    /// Feeds bytes and returns every event completed by them.
    public mutating func feed(_ bytes: Data) -> [SSEMessage] {
        var messages: [SSEMessage] = []
        for byte in bytes {
            if sawCR {
                sawCR = false
                if byte == 0x0A { continue }  // CRLF: the CR already ended the line
            }
            switch byte {
            case 0x0A:
                if let message = endLine() { messages.append(message) }
            case 0x0D:
                sawCR = true
                if let message = endLine() { messages.append(message) }
            default:
                buffer.append(byte)
            }
        }
        return messages
    }

    public mutating func feed(_ text: String) -> [SSEMessage] {
        feed(Data(text.utf8))
    }

    /// Clears partial state, e.g. before a reconnect. Keeps the last event id.
    public mutating func reset() {
        buffer.removeAll()
        eventType = ""
        dataLines.removeAll()
        hasData = false
        sawCR = false
        atStart = true
    }

    private mutating func endLine() -> SSEMessage? {
        var bytes = buffer
        buffer.removeAll(keepingCapacity: true)
        if atStart {
            atStart = false
            if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        }
        if bytes.isEmpty { return dispatch() }
        let line = String(decoding: bytes, as: UTF8.self)
        if line.hasPrefix(":") {
            commentCount += 1
            return nil
        }
        let field: Substring
        var value: Substring
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            value = line[line.index(after: colon)...]
            if value.hasPrefix(" ") { value = value.dropFirst() }
        } else {
            field = Substring(line)
            value = ""
        }
        switch field {
        case "data":
            dataLines.append(String(value))
            hasData = true
        case "event":
            eventType = String(value)
        case "id":
            if !value.contains("\0") { lastEventID = String(value) }
        case "retry":
            if let ms = Int(value), ms >= 0 { retryMilliseconds = ms }
        default:
            break  // unknown fields are ignored by the spec
        }
        return nil
    }

    private mutating func dispatch() -> SSEMessage? {
        defer {
            eventType = ""
            dataLines.removeAll()
            hasData = false
        }
        guard hasData else { return nil }
        return SSEMessage(
            event: eventType.isEmpty ? "message" : eventType,
            data: dataLines.joined(separator: "\n"),
            id: lastEventID
        )
    }
}
