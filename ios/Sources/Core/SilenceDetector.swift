// Copyright 2026 Max97k
// SPDX-License-Identifier: Apache-2.0

import Foundation

public struct SilenceDetector: Sendable {
    public enum Decision: Equatable, Sendable {
        case continueListening
        case finishSpeech
        case timeoutNoSpeech
    }

    public let speechThreshold: Float
    public let silenceDuration: TimeInterval
    public let initialNoSpeechTimeout: TimeInterval
    public let maxDuration: TimeInterval

    private var startTime: TimeInterval = 0
    private var lastSpeechTime: TimeInterval = 0
    private var hasDetectedSpeech: Bool = false

    public init(
        speechThreshold: Float = 0.08,
        silenceDuration: TimeInterval = 1.2,
        initialNoSpeechTimeout: TimeInterval = 6.0,
        maxDuration: TimeInterval = 30.0
    ) {
        self.speechThreshold = speechThreshold
        self.silenceDuration = silenceDuration
        self.initialNoSpeechTimeout = initialNoSpeechTimeout
        self.maxDuration = maxDuration
    }

    public mutating func start(at now: TimeInterval) {
        startTime = now
        lastSpeechTime = now
        hasDetectedSpeech = false
    }

    public mutating func feed(level: Float, at now: TimeInterval) -> Decision {
        if now - startTime >= maxDuration {
            return .finishSpeech
        }
        if level >= speechThreshold {
            hasDetectedSpeech = true
            lastSpeechTime = now
            return .continueListening
        }
        if hasDetectedSpeech && (now - lastSpeechTime >= silenceDuration) {
            return .finishSpeech
        }
        if !hasDetectedSpeech && (now - startTime >= initialNoSpeechTimeout) {
            return .timeoutNoSpeech
        }
        return .continueListening
    }
}
