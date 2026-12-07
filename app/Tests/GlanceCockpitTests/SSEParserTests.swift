import Foundation
import XCTest

@testable import GlanceCockpit

final class SSEParserTests: XCTestCase {
    func testParsesDataLinesAndSkipsComments() {
        var parser = SSEParser()
        let messages = parser.feed(": heartbeat\n\ndata: {\"a\":1}\n\n: heartbeat\n\ndata: two\n\n")
        XCTAssertEqual(messages.map(\.data), ["{\"a\":1}", "two"])
        XCTAssertEqual(messages.map(\.event), ["message", "message"])
        XCTAssertEqual(parser.commentCount, 2)
    }

    func testJoinsMultiLineDataWithNewlines() {
        var parser = SSEParser()
        let messages = parser.feed("data: first\ndata:second\ndata:  third\n\n")
        // Only one leading space is stripped.
        XCTAssertEqual(messages, [SSEMessage(data: "first\nsecond\n third")])
    }

    func testHandlesCRLFAndBareCR() {
        var parser = SSEParser()
        XCTAssertEqual(parser.feed("data: a\r\n\r\ndata: b\r\rdata: c\n\n").map(\.data), ["a", "b", "c"])
    }

    func testCRLFSplitAcrossChunksIsOneLineEnd() {
        var parser = SSEParser()
        XCTAssertEqual(parser.feed("data: a\r").map(\.data), [])
        XCTAssertEqual(parser.feed("\n\r").map(\.data), ["a"])
        XCTAssertEqual(parser.feed("\ndata: b\n\n").map(\.data), ["b"])
    }

    func testEveryByteSplitGivesTheSameEvents() {
        let stream = "data: {\"type\":\"x\",\"data\":{\"delta\":\"héllo 🚀\"}}\n\n: hb\r\n\r\nevent: custom\nid: 7\ndata: a\ndata: b\n\n"
        var whole = SSEParser()
        let expected = whole.feed(stream)
        XCTAssertEqual(expected.count, 2)
        let bytes = Array(stream.utf8)
        for cut in 1..<bytes.count {
            var parser = SSEParser()
            let got = parser.feed(Data(bytes[..<cut])) + parser.feed(Data(bytes[cut...]))
            XCTAssertEqual(got, expected, "split at byte \(cut)")
        }
        // And one byte at a time.
        var parser = SSEParser()
        let got = bytes.flatMap { parser.feed(Data([$0])) }
        XCTAssertEqual(got, expected)
    }

    func testEventIdAndRetryFields() {
        var parser = SSEParser()
        let messages = parser.feed("retry: 2500\nevent: effect/http-api/stream/failure\nid: 42\ndata: boom\n\ndata: next\n\n")
        XCTAssertEqual(messages[0], SSEMessage(event: "effect/http-api/stream/failure", data: "boom", id: "42"))
        // The last event id persists; the event type does not.
        XCTAssertEqual(messages[1], SSEMessage(event: "message", data: "next", id: "42"))
        XCTAssertEqual(parser.retryMilliseconds, 2500)
    }

    func testBlankLinesWithoutDataDispatchNothing() {
        var parser = SSEParser()
        XCTAssertEqual(parser.feed("\n\n\nevent: x\n\n: c\n\n"), [])
        XCTAssertEqual(parser.feed("data\n\n"), [SSEMessage(data: "")])  // field with no colon
    }

    func testIncompleteEventIsHeldUntilBlankLine() {
        var parser = SSEParser()
        XCTAssertEqual(parser.feed("data: partial"), [])
        XCTAssertEqual(parser.feed("\n"), [])
        XCTAssertEqual(parser.feed("\n"), [SSEMessage(data: "partial")])
    }

    func testStripsByteOrderMarkAndIgnoresUnknownFields() {
        var parser = SSEParser()
        let bom = Data([0xEF, 0xBB, 0xBF]) + Data("data: x\nfoo: bar\n\n".utf8)
        XCTAssertEqual(parser.feed(bom), [SSEMessage(data: "x")])
    }

    func testResetDropsPartialEvent() {
        var parser = SSEParser()
        _ = parser.feed("data: half")
        parser.reset()
        XCTAssertEqual(parser.feed("data: whole\n\n").map(\.data), ["whole"])
    }

    func testParsesTheWholeRecordingIntoEvents() {
        var parser = SSEParser()
        let messages = parser.feed(RecordedEvents.sse)
        XCTAssertEqual(messages.count, 358)
        XCTAssertGreaterThan(parser.commentCount, 0)
        XCTAssertTrue(messages.allSatisfy { EventDecoder.decode($0.data) != nil })
    }
}

final class EventDecoderTests: XCTestCase {
    func testKnownTypesFromTheRecordingDecodeTyped() {
        var parser = SSEParser()
        let envelopes = parser.feed(RecordedEvents.sse).compactMap { EventDecoder.decode($0.data) }
        let ignored: Set<String> = [
            "session.inbox.delivered", "session.step.first-token", "session.step.streamed", "session.instructions.updated",
            "session.tool.input.ended", "session.tool.progress", "session.permissions", "shell.created", "shell.exited",
            "experimental.job.updated", "project.updated",
        ]
        var typed = Set<String>()
        for envelope in envelopes {
            if case .other = envelope.event {
                XCTAssertTrue(ignored.contains(envelope.type), "\(envelope.type) should decode")
            } else {
                typed.insert(envelope.type)
            }
        }
        for type in [
            "server.connected", "session.created", "session.renamed", "session.execution.started", "session.execution.failed",
            "session.execution.succeeded", "session.execution.interrupted", "session.text.delta", "session.tool.called",
            "permission.asked", "permission.replied", "form.created", "form.replied", "form.cancelled", "session.usage.updated",
            "session.inbox.enqueued", "session.reasoning.delta",
        ] {
            XCTAssertTrue(typed.contains(type), "recording should contain a typed \(type)")
        }
    }

    func testEnvelopeFields() throws {
        let text = #"{"id":"evt_1","created":1796668851011,"type":"session.renamed","location":{"directory":"/p"},"data":{"sessionID":"ses_1","title":"New"},"durable":{"seq":1}}"#
        let envelope = try XCTUnwrap(EventDecoder.decode(text))
        XCTAssertEqual(envelope.id, "evt_1")
        XCTAssertEqual(envelope.directory, "/p")
        XCTAssertEqual(envelope.createdDate, Date(timeIntervalSince1970: 1_796_668_851.011))
        XCTAssertEqual(envelope.event, .sessionRenamed(.init(sessionID: "ses_1", title: "New")))
        XCTAssertEqual(envelope.event.sessionID, "ses_1")
    }

    func testUnknownTypeAndBadPayloadBecomeOther() throws {
        let unknown = try XCTUnwrap(EventDecoder.decode(#"{"type":"session.teleported","data":{"sessionID":"s","where":"mars"}}"#))
        XCTAssertEqual(unknown.event, .other(type: "session.teleported"))
        // Known type, payload missing its session id.
        let broken = try XCTUnwrap(EventDecoder.decode(#"{"type":"session.text.delta","data":{"delta":"x"}}"#))
        XCTAssertEqual(broken.event, .other(type: "session.text.delta"))
        // Known type, extra and missing optional fields are fine.
        let loose = try XCTUnwrap(EventDecoder.decode(#"{"type":"permission.asked","data":{"id":"per_1","sessionID":"s","action":"shell","future":[1,2]}}"#))
        guard case .permissionAsked(let request) = loose.event else { return XCTFail("\(loose.event)") }
        XCTAssertEqual(request.resources, [])
    }

    func testNonEnvelopesAreNil() {
        XCTAssertNil(EventDecoder.decode("not json"))
        XCTAssertNil(EventDecoder.decode(#"{"data":{}}"#))
        XCTAssertNil(EventDecoder.decode("[1,2]"))
    }

    func testDecodesSpecOnlyShapes() throws {
        let retry = try XCTUnwrap(EventDecoder.decode(#"{"type":"session.retry.scheduled","data":{"sessionID":"s","assistantMessageID":"m","attempt":2,"at":1796668900000,"error":{"type":"provider","message":"rate limited","status":429}}}"#))
        guard case .retryScheduled(let p) = retry.event else { return XCTFail() }
        XCTAssertEqual(p.attempt, 2)
        XCTAssertEqual(p.error?.status, 429)

        let status = try XCTUnwrap(EventDecoder.decode(#"{"type":"session.status","data":{"sessionID":"s","status":{"type":"retry","attempt":1,"message":"busy","next":5}}}"#))
        guard case .sessionStatus(let s) = status.event else { return XCTFail() }
        XCTAssertEqual(s.status.type, "retry")
    }
}
