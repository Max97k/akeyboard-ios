// Copyright 2026 Max97k
// SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import AKeyboard

final class SilenceDetectorTests: XCTestCase {
    func testSpeechThenSilenceFinishes() {
        var detector = SilenceDetector(speechThreshold: 0.08, silenceDuration: 1.2, initialNoSpeechTimeout: 6.0, maxDuration: 30.0)
        detector.start(at: 0)
        XCTAssertEqual(detector.feed(level: 0.02, at: 0.5), .continueListening)
        XCTAssertEqual(detector.feed(level: 0.25, at: 1.0), .continueListening)
        XCTAssertEqual(detector.feed(level: 0.01, at: 2.1), .continueListening)
        XCTAssertEqual(detector.feed(level: 0.01, at: 2.2), .finishSpeech)
    }

    func testBriefPauseResetsSilenceTimer() {
        var detector = SilenceDetector(speechThreshold: 0.08, silenceDuration: 1.2, initialNoSpeechTimeout: 6.0, maxDuration: 30.0)
        detector.start(at: 0)
        XCTAssertEqual(detector.feed(level: 0.20, at: 1.0), .continueListening)
        XCTAssertEqual(detector.feed(level: 0.01, at: 1.5), .continueListening)
        XCTAssertEqual(detector.feed(level: 0.30, at: 1.8), .continueListening)
        XCTAssertEqual(detector.feed(level: 0.01, at: 2.9), .continueListening)
        XCTAssertEqual(detector.feed(level: 0.01, at: 3.0), .finishSpeech)
    }

    func testNoSpeechTimesOut() {
        var detector = SilenceDetector(speechThreshold: 0.08, silenceDuration: 1.2, initialNoSpeechTimeout: 6.0, maxDuration: 30.0)
        detector.start(at: 10.0)
        XCTAssertEqual(detector.feed(level: 0.01, at: 15.9), .continueListening)
        XCTAssertEqual(detector.feed(level: 0.01, at: 16.0), .timeoutNoSpeech)
    }

    func testMaxDurationCapFinishes() {
        var detector = SilenceDetector(speechThreshold: 0.08, silenceDuration: 1.2, initialNoSpeechTimeout: 6.0, maxDuration: 30.0)
        detector.start(at: 0)
        XCTAssertEqual(detector.feed(level: 0.50, at: 29.9), .continueListening)
        XCTAssertEqual(detector.feed(level: 0.50, at: 30.0), .finishSpeech)
    }
}
