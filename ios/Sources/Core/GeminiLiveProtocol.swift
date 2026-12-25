// Copyright 2026 Max97k
// SPDX-License-Identifier: Apache-2.0

import Foundation

public enum GeminiLiveError: Error, Equatable, Sendable {
    case invalidKey
    case quotaExceeded
    case regionNotSupported
    case network(String)

    public var code: String {
        switch self {
        case .invalidKey: "InvalidKey"
        case .quotaExceeded: "QuotaExceeded"
        case .regionNotSupported: "RegionNotSupported"
        case .network: "Network"
        }
    }

    public var userMessage: String {
        switch self {
        case .invalidKey:
            return "API Key 無效或無權限，請至設定頁檢查。"
        case .quotaExceeded:
            return "已達 API 配額上限，請稍後再試或檢查 AI Studio 額度。"
        case .regionNotSupported:
            return "目前所在區域或網路出口不支援 Gemini API。"
        case .network(let detail):
            return detail.isEmpty ? "網路連線失敗" : "連線錯誤：\(detail)"
        }
    }
}

public enum GeminiServerEvent: Equatable, Sendable {
    case setupComplete
    case interim(String)
    case finalText(String)
    case turnComplete
    case serverError(code: Int?, status: String?, message: String)
    case ignored
}

public enum GeminiLiveProtocol {
    public static let defaultWSBaseURL =
        "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
    public static let modelsListURL =
        "https://generativelanguage.googleapis.com/v1beta/models"

    public static let setupTimeoutSeconds: Double = 10
    public static let idleTTLSeconds: Double = 45
    public static let finalizeWaitSeconds: Double = 2

    public static let activityStartJSON = #"{"realtimeInput":{"activityStart":{}}}"#
    public static let activityEndJSON = #"{"realtimeInput":{"activityEnd":{}}}"#

    public static func cleanModelId(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("models/") {
            return String(trimmed.dropFirst("models/".count))
        }
        return trimmed
    }

    public static func makeSetupJSON(
        modelId: String,
        languageCodes: [String],
        mode: TranscriptionMode
    ) throws -> String {
        let clean = cleanModelId(modelId)
        let isTranscribe = clean.localizedCaseInsensitiveContains("transcribe")

        let transcription: [String: Any] = isTranscribe
            ? ["languageCodes": languageCodes, "mode": mode.rawValue]
            : [:]

        let payload: [String: Any] = [
            "setup": [
                "model": "models/\(clean)",
                "generationConfig": [
                    "responseModalities": [isTranscribe ? "TEXT" : "AUDIO"],
                ],
                "inputAudioTranscription": transcription,
                "realtimeInputConfig": [
                    "automaticActivityDetection": [
                        "disabled": true,
                    ],
                ],
            ],
        ]

        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    public static func encodeAudioFrame(pcmData: Data) -> String {
        let b64 = pcmData.base64EncodedString()
        return #"{"realtimeInput":{"audio":{"mimeType":"audio/pcm;rate=16000","data":""# + b64 + #""}}}"#
    }

    public static func makeWebSocketRequest(
        apiKey: String,
        authMode: GeminiAuthMode,
        baseURL: String = defaultWSBaseURL
    ) throws -> URLRequest {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw GeminiLiveError.invalidKey
        }
        switch authMode {
        case .header:
            guard let url = URL(string: baseURL) else {
                throw GeminiLiveError.network("Invalid WebSocket URL")
            }
            var request = URLRequest(url: url)
            request.setValue(trimmedKey, forHTTPHeaderField: "x-goog-api-key")
            return request
        case .query:
            guard var components = URLComponents(string: baseURL) else {
                throw GeminiLiveError.network("Invalid WebSocket URL")
            }
            var items = components.queryItems ?? []
            items.append(URLQueryItem(name: "key", value: trimmedKey))
            components.queryItems = items
            guard let url = components.url else {
                throw GeminiLiveError.network("Invalid WebSocket URL")
            }
            return URLRequest(url: url)
        }
    }

    public static func parseServerMessage(_ text: String) -> GeminiServerEvent {
        guard let data = text.data(using: .utf8),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .ignored
        }

        if root["setupComplete"] != nil {
            return .setupComplete
        }

        if let errObj = root["error"] as? [String: Any] {
            let code = errObj["code"] as? Int
            let status = errObj["status"] as? String
            let message = (errObj["message"] as? String) ?? "Server error"
            return .serverError(code: code, status: status, message: message)
        }

        if let content = root["serverContent"] as? [String: Any] {
            if let finalObj = content["inputTranscription"] as? [String: Any],
               let finalStr = finalObj["text"] as? String,
               !finalStr.isEmpty {
                return .finalText(finalStr)
            }
            if let interimObj = content["interimInputTranscription"] as? [String: Any],
               let interimStr = interimObj["text"] as? String,
               !interimStr.isEmpty {
                return .interim(interimStr)
            }
            if let turnDone = content["turnComplete"] as? Bool, turnDone {
                return .turnComplete
            }
        }

        return .ignored
    }

    public static func classifyError(
        httpStatus: Int? = nil,
        closeCode: Int? = nil,
        message: String,
        status: String = ""
    ) -> GeminiLiveError {
        let combined = "\(status) \(message)"
        let lower = combined.lowercased()

        if lower.contains("location is not supported")
            || lower.contains("regional restrictions")
            || (lower.contains("failed_precondition") && lower.contains("location")) {
            return .regionNotSupported
        }

        if httpStatus == 401 || httpStatus == 403 {
            return .invalidKey
        }
        if httpStatus == 400 && lower.contains("api_key_invalid") {
            return .invalidKey
        }
        if lower.contains("api_key_invalid")
            || lower.contains("api key")
            || lower.contains("unauthorized")
            || lower.contains("permission_denied")
            || (closeCode == 1008 && lower.contains("permission")) {
            return .invalidKey
        }

        if httpStatus == 429 || lower.contains("quota") || lower.contains("resource_exhausted") {
            return .quotaExceeded
        }

        if let closeCode, closeCode != 1000 {
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return .network(trimmed.isEmpty ? "WS \(closeCode)" : "WS \(closeCode): \(trimmed)")
        }

        return .network(message.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
