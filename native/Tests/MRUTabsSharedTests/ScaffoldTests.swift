import XCTest
@testable import MRUTabsShared

final class MRUTabsSharedTests: XCTestCase {
    func testNativeMessagingRoundTripAndPartialReads() throws {
        let msg1 = Data(#"{"type":"hello","protocol":1}"#.utf8)
        let msg2 = Data(#"{"type":"focus","focused":true,"windowId":42}"#.utf8)
        let empty = Data()

        let frame1 = try NativeMessagingFraming.encode(msg1)
        let frame2 = try NativeMessagingFraming.encode(msg2)
        let frameEmpty = try NativeMessagingFraming.encode(empty)

        var combined = Data()
        combined.append(frame1)
        combined.append(frameEmpty)
        combined.append(frame2)

        // Feed 1 byte at a time to stress partial header & payload reads
        var decoder = NativeMessagingDecoder()
        var decoded: [Data] = []
        for byte in combined {
            decoded.append(contentsOf: try decoder.append(Data([byte])))
        }

        XCTAssertEqual(decoded, [msg1, empty, msg2])
    }

    func testNativeMessagingRejectsOversizeEncodeAndDecode() throws {
        let big = Data(repeating: 0x41, count: 100)
        XCTAssertThrowsError(try NativeMessagingFraming.encode(big, maxBytes: 50)) { err in
            XCTAssertEqual(err as? NativeMessagingError, .messageTooLarge(length: 100, maxBytes: 50))
        }

        let validFrame = try NativeMessagingFraming.encode(big, maxBytes: 200)
        var smallDecoder = NativeMessagingDecoder(maxMessageBytes: 50)
        XCTAssertThrowsError(try smallDecoder.append(validFrame)) { err in
            XCTAssertEqual(err as? NativeMessagingError, .messageTooLarge(length: 100, maxBytes: 50))
        }
    }

    func testNDJSONPartialAndCoalescedLines() throws {
        let raw = Data("{\"a\":1}\n\n{\"b\":2}\r\n{\"c\":3}\n".utf8)
        var decoder = NDJSONDecoder()
        var lines: [Data] = []
        for i in stride(from: 0, to: raw.count, by: 3) {
            let end = min(i + 3, raw.count)
            lines.append(contentsOf: try decoder.append(raw[i..<end]))
        }
        XCTAssertEqual(
            lines.map { String(data: $0, encoding: .utf8) },
            ["{\"a\":1}", "{\"b\":2}", "{\"c\":3}"]
        )
    }

    func testNDJSONRejectsOversizeLine() {
        var decoder = NDJSONDecoder(maxLineBytes: 10)
        XCTAssertThrowsError(try decoder.append(Data("12345678901".utf8))) { err in
            XCTAssertEqual(err as? NDJSONError, .lineTooLarge(length: 11, maxBytes: 10))
        }
    }

    func testProtocolCodableRoundTrip() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        let extMessages: [ExtensionMessage] = [
            .hello(protocolVersion: 1, extVersion: "0.1.0", focused: true, windowId: 7),
            .focus(focused: false, windowId: nil),
            .tabs(sessionId: 3, tabs: [
                TabItem(tabId: 10, windowId: 7, title: "Example", url: "https://www.example.com/path")
            ]),
            .icons(sessionId: 3, icons: ["10": "data:image/png;base64,AA=="]),
            .checkPermission,
            .error(sessionId: 3, message: "boom")
        ]

        for msg in extMessages {
            let data = try encoder.encode(msg)
            let decoded = try decoder.decode(ExtensionMessage.self, from: data)
            XCTAssertEqual(decoded, msg)
        }

        let appMessages: [AppMessage] = [
            .begin(sessionId: 1),
            .commit(sessionId: 1, presses: -2),
            .closeTab(sessionId: 1, tabId: 42),
            .cancel(sessionId: 1),
            .permissionStatus(granted: false, message: "Grant permission"),
            .permissionStatus(granted: true, message: nil),
            .error(sessionId: nil, message: "app_not_running"),
            .hostReady
        ]

        for msg in appMessages {
            let data = try encoder.encode(msg)
            let decoded = try decoder.decode(AppMessage.self, from: data)
            XCTAssertEqual(decoded, msg)
        }
    }

    func testTabItemDisplayDomain() {
        let tab = TabItem(tabId: 1, windowId: 1, title: "Docs", url: "https://www.github.com/apple/swift")
        XCTAssertEqual(tab.displayDomain, "github.com")
    }
}
