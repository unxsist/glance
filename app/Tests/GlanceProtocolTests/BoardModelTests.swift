@testable import GlanceProtocol
import XCTest

/// INFO's board byte (docs/protocol.md, section 3) and the names a person
/// types for a board.
final class BoardModelTests: XCTestCase {
    private func info(board: UInt8, maxBaud: UInt32 = 2_000_000) -> BoardInfo {
        var info = BoardInfo()
        info.firmwareVersion = (0, 5, 0)
        info.panel = PanelKind.st7789.rawValue
        info.touch = TouchKind.xpt2046.rawValue
        info.uid = [0x24, 0x0a, 0xc4, 1, 2, 3]
        info.panelID = 0x52_85_85
        info.features = [.scroll]
        info.maxBaud = maxBaud
        info.board = board
        return info
    }

    func testA24ImageSendsTheThirtyEightBytesItAlwaysHas() throws {
        let payload = info(board: 0).payload
        XCTAssertEqual(payload.count, 38, "the 2.4\" image leaves the board byte off")
        let decoded = try XCTUnwrap(BoardInfo(payload: payload))
        XCTAssertEqual(decoded.board, 0)
        XCTAssertEqual(decoded.boardModel, .esp32_2432S024)
    }

    func testA28ImageAppendsItsBoardAfterMaxBaud() throws {
        let payload = info(board: 1).payload
        XCTAssertEqual(payload.count, 39)
        XCTAssertEqual(payload[38], 1)
        XCTAssertEqual(Array(payload[34..<38]), [0x80, 0x84, 0x1E, 0x00], "max_baud stays at 34, little-endian 2000000")
        let decoded = try XCTUnwrap(BoardInfo(payload: payload))
        XCTAssertEqual(decoded.boardModel, .esp32_2432S028)
        // Every field an older host reads is where it was.
        XCTAssertEqual(decoded.firmwareString, "0.5.0")
        XCTAssertEqual(decoded.panelKind, .st7789)
        XCTAssertEqual(decoded.touchKind, .xpt2046)
        XCTAssertEqual(decoded.uidString, "24:0a:c4:01:02:03")
        XCTAssertEqual(decoded.maxBaud, 2_000_000)
        XCTAssertEqual(decoded.features, [.scroll])
        var withoutBoard = decoded
        withoutBoard.board = 0
        XCTAssertEqual(withoutBoard, try XCTUnwrap(BoardInfo(payload: Array(payload.prefix(38)))))
    }

    func testTheBoardByteNeedsMaxBaudInFrontOfIt() throws {
        let payload = info(board: 1, maxBaud: 0).payload
        XCTAssertEqual(payload.count, 39, "max_baud is written as 0 so the board lands at 38")
        let decoded = try XCTUnwrap(BoardInfo(payload: payload))
        XCTAssertEqual(decoded.maxBaud, 0)
        XCTAssertEqual(decoded.boardModel, .esp32_2432S028)
    }

    func testShortAndUnknownINFOs() throws {
        // Firmware 0.1 sent 34 bytes: no max_baud, no board.
        let old = try XCTUnwrap(BoardInfo(payload: Array(info(board: 0).payload.prefix(34))))
        XCTAssertEqual(old.maxBaud, 0)
        XCTAssertEqual(old.boardModel, .esp32_2432S024)
        // A board id from newer firmware is kept, but not named.
        let newer = try XCTUnwrap(BoardInfo(payload: info(board: 9).payload))
        XCTAssertEqual(newer.board, 9)
        XCTAssertNil(newer.boardModel)
        // Bytes after the board byte (a later field) do not upset the decoder.
        let longer = try XCTUnwrap(BoardInfo(payload: info(board: 1).payload + [7, 7, 7]))
        XCTAssertEqual(longer.boardModel, .esp32_2432S028)
    }

    func testNamesForTheBoards() {
        XCTAssertEqual(BoardModel.esp32_2432S024.model, "ESP32-2432S024")
        XCTAssertEqual(BoardModel.esp32_2432S028.displayName, "ESP32-2432S028 (2.8\")")
        XCTAssertEqual(BoardModel.esp32_2432S028.slug, "2432s028")
        for name in ["2432s028", "ESP32-2432S028", "esp32-2432s028r", "2.8", "2.8\"", "28", "s028", " CYD "] {
            XCTAssertEqual(BoardModel(name: name), .esp32_2432S028, name)
        }
        for name in ["2432s024", "ESP32-2432S024R", "2.4", "24"] {
            XCTAssertEqual(BoardModel(name: name), .esp32_2432S024, name)
        }
        for name in ["", "2432s032", "3.5", "esp32"] {
            XCTAssertNil(BoardModel(name: name), name)
        }
        XCTAssertEqual(BoardModel.allCases.map(\.rawValue), [0, 1], "the ids are INFO's, in order")
    }

    func testAVirtualBoardReportsTheBoardItPlays() {
        let queue = DispatchQueue(label: "test.board-model")
        let board = VirtualBoard()
        board.reportedBoard = .esp32_2432S028
        let session = BoardSession(transport: board.makeTransport(queue: queue), queue: queue)
        let seen = Locked<BoardInfo?>(nil)
        session.onInfo = { info in seen.set(info) }
        queue.async { session.start() }
        let deadline = Date().addingTimeInterval(5)
        while seen.get() == nil && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        queue.sync { session.close() }
        XCTAssertEqual(seen.get()?.boardModel, .esp32_2432S028)
        XCTAssertEqual(seen.get()?.board, 1)
    }
}

private final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ v: T) { lock.lock(); value = v; lock.unlock() }
}
