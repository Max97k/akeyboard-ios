// Copyright 2026 Max97k
// SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import AKeyboard

final class GeminiLiveProtocolTests: XCTestCase {
    func testMakeSetupJSONTranscribeSmart() throws {
        let jsonStr = try GeminiLiveProtocol.makeSetupJSON(
            modelId: "models/gemini-3.5-transcribe-live",
            languageCodes: ["zh-TW"],
            mode: .smart
        )
        let root = try JSONSerialization.jsonObject(with: Data(jsonStr.utf8)) as? [String: Any]
        let setup = root?["setup"] as? [String: Any]
        XCTAssertEqual(setup?["model"] as? String, "models/gemini-3.5-transcribe-live")

        let genConfig = setup?["generationConfig"] as? [String: Any]
        XCTAssertEqual(genConfig?["responseModalities"] as? [String], ["TEXT"])

        let trans = setup?["inputAudioTranscription"] as? [String: Any]
        XCTAssertEqual(trans?["languageCodes"] as? [String], ["zh-TW"])
        XCTAssertEqual(trans?["mode"] as? String, "SMART")

        let rt = setup?["realtimeInputConfig"] as? [String: Any]
        let aad = rt?["automaticActivityDetection"] as? [String: Any]
        XCTAssertEqual(aad?["disabled"] as? Bool, true)
    }

    func testMakeSetupJSONNonTranscribeUsesAudioModality() throws {
        let jsonStr = try GeminiLiveProtocol.makeSetupJSON(
            modelId: "gemini-2.5-flash",
            languageCodes: ["zh-TW"],
            mode: .verbatim
        )
        let root = try JSONSerialization.jsonObject(with: Data(jsonStr.utf8)) as? [String: Any]
        let setup = root?["setup"] as? [String: Any]
        let genConfig = setup?["generationConfig"] as? [String: Any]
        XCTAssertEqual(genConfig?["responseModalities"] as? [String], ["AUDIO"])
        let trans = setup?["inputAudioTranscription"] as? [String: Any]
        XCTAssertTrue(trans?.isEmpty == true)
    }

    func testEncodeAudioFrame() throws {
        let pcm = Data([0x01, 0x02, 0x03, 0x04])
        let jsonStr = GeminiLiveProtocol.encodeAudioFrame(pcmData: pcm)
        let root = try JSONSerialization.jsonObject(with: Data(jsonStr.utf8)) as? [String: Any]
        let rt = root?["realtimeInput"] as? [String: Any]
        let audio = rt?["audio"] as? [String: Any]
        XCTAssertEqual(audio?["mimeType"] as? String, "audio/pcm;rate=16000")
        XCTAssertEqual(audio?["data"] as? String, pcm.base64EncodedString())
    }

    func testMakeWebSocketRequestHeaderAndQueryModes() throws {
        let headerReq = try GeminiLiveProtocol.makeWebSocketRequest(apiKey: "TEST_KEY", authMode: .header)
        XCTAssertEqual(headerReq.value(forHTTPHeaderField: "x-goog-api-key"), "TEST_KEY")
        XCTAssertFalse(headerReq.url?.absoluteString.contains("TEST_KEY") ?? true)

        let queryReq = try GeminiLiveProtocol.makeWebSocketRequest(apiKey: "TEST_KEY", authMode: .query)
        XCTAssertNil(queryReq.value(forHTTPHeaderField: "x-goog-api-key"))
        XCTAssertTrue(queryReq.url?.absoluteString.contains("key=TEST_KEY") ?? false)
    }

    func testParseServerMessages() {
        XCTAssertEqual(GeminiLiveProtocol.parseServerMessage(#"{"setupComplete":{}}"#), .setupComplete)
        XCTAssertEqual(
            GeminiLiveProtocol.parseServerMessage(#"{"serverContent":{"interimInputTranscription":{"text":"你好"}}}"#),
            .interim("你好")
        )
        XCTAssertEqual(
            GeminiLiveProtocol.parseServerMessage(#"{"serverContent":{"inputTranscription":{"text":"你好世界"}}}"#),
            .finalText("你好世界")
        )
        XCTAssertEqual(
            GeminiLiveProtocol.parseServerMessage(#"{"serverContent":{"turnComplete":true}}"#),
            .turnComplete
        )
        XCTAssertEqual(
            GeminiLiveProtocol.parseServerMessage(#"{"error":{"code":403,"status":"PERMISSION_DENIED","message":"bad key"}}"#),
            .serverError(code: 403, status: "PERMISSION_DENIED", message: "bad key")
        )
    }

    func testClassifyErrors() {
        XCTAssertEqual(GeminiLiveProtocol.classifyError(httpStatus: 403, message: "denied"), .invalidKey)
        XCTAssertEqual(GeminiLiveProtocol.classifyError(httpStatus: 400, message: "API_KEY_INVALID"), .invalidKey)
        XCTAssertEqual(GeminiLiveProtocol.classifyError(httpStatus: 429, message: "quota"), .quotaExceeded)
        XCTAssertEqual(
            GeminiLiveProtocol.classifyError(message: "User location is not supported for the API use."),
            .regionNotSupported
        )
        XCTAssertEqual(
            GeminiLiveProtocol.classifyError(closeCode: 1006, message: "dropped"),
            .network("WS 1006: dropped")
        )
    }
}
