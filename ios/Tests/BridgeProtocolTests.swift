// Copyright 2026 Max97k
// SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import AKeyboard

final class BridgeProtocolTests: XCTestCase {
    func testEncodeTextAndKeyLines() throws {
        let textData = try BridgeCommand.text("你好 🚀").encodeLine()
        XCTAssertEqual(textData.last, 0x0A)
        let json = try JSONSerialization.jsonObject(with: textData.dropLast()) as? [String: Any]
        XCTAssertEqual(json?["type"] as? String, "text")
        XCTAssertEqual(json?["value"] as? String, "你好 🚀")

        let keyData = try BridgeCommand.key(.enter).encodeLine()
        let keyJson = try JSONSerialization.jsonObject(with: keyData.dropLast()) as? [String: Any]
        XCTAssertEqual(keyJson?["type"] as? String, "key")
        XCTAssertEqual(keyJson?["key"] as? String, "ENTER")
    }

    func testEncodeLineRejectsOverflow() {
        let oversized = String(repeating: "a", count: BridgeProtocolConstants.maxLineBytes + 1)
        XCTAssertThrowsError(try BridgeCommand.text(oversized).encodeLine())
    }

    func testByteChunkerAndLineBufferRoundTripAt20Bytes() throws {
        let original = try BridgeCommand.text("測試中文與 emoji 🚀🎉 的 BLE 20-byte 分片重組").encodeLine()
        let chunks = ByteChunker.chunk(original, maxChunkLength: 20)
        XCTAssertGreaterThan(chunks.count, 2)
        XCTAssertTrue(chunks.allSatisfy { $0.count <= 20 })

        var buffer = LineBuffer()
        var lines: [Data] = []
        for chunk in chunks {
            lines.append(contentsOf: try buffer.feed(chunk))
        }
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0] + Data([0x0A]), original)
    }

    func testLineBufferRejectsOverflow() {
        var buffer = LineBuffer(maxBytes: 16)
        XCTAssertThrowsError(try buffer.feed(Data(repeating: 0x61, count: 17)))
    }

    func testDecodeResponse() {
        switch BridgeResponse.decodeLine(Data(#"{"ok":true}"#.utf8)) {
        case .success(let res):
            XCTAssertTrue(res.ok)
            XCTAssertNil(res.err)
        case .failure(let err):
            XCTFail("Unexpected failure: \(err)")
        }

        switch BridgeResponse.decodeLine(Data(#"{"ok":false,"err":"uipi"}"#.utf8)) {
        case .success(let res):
            XCTAssertFalse(res.ok)
            XCTAssertEqual(res.err, "uipi")
        case .failure(let err):
            XCTFail("Unexpected failure: \(err)")
        }
    }

    func testDiagnosticsRedact() {
        let input = "wss://example.com/ws?key=SECRET123&foo=bar raw=SECRET123"
        let output = DiagnosticsStore.redact(input, secret: "SECRET123")
        XCTAssertFalse(output.contains("SECRET123"))
        XCTAssertTrue(output.contains("REDACTED"))
    }
}
