// Copyright 2026 Max97k
// SPDX-License-Identifier: Apache-2.0

import Combine
import Foundation

public enum ModelChoice: String, CaseIterable, Identifiable, Sendable {
    case transcribeDefault = "gemini-3.5-transcribe-live"
    case custom = "custom"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .transcribeDefault: "gemini-3.5-transcribe-live（預設）"
        case .custom: "自訂模型 ID"
        }
    }
}

public enum TranscriptionMode: String, CaseIterable, Identifiable, Sendable {
    case smart = "SMART"
    case verbatim = "VERBATIM"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .smart: "SMART（去贅字）"
        case .verbatim: "VERBATIM（逐字）"
        }
    }
}

public enum LanguagePreset: String, CaseIterable, Identifiable, Sendable {
    case zhTW = "zh-TW"
    case zhTWEnUS = "zh-TW,en-US"
    case auto = ""
    case zhCN = "zh-CN"
    case enUS = "en-US"
    case jaJP = "ja-JP"
    case koKR = "ko-KR"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .zhTW: "繁體中文 (zh-TW)"
        case .zhTWEnUS: "中英混合 (zh-TW + en-US)"
        case .auto: "自動偵測"
        case .zhCN: "簡體中文 (zh-CN)"
        case .enUS: "English (en-US)"
        case .jaJP: "日本語 (ja-JP)"
        case .koKR: "한국어 (ko-KR)"
        }
    }

    public var codes: [String] {
        guard !rawValue.isEmpty else { return [] }
        return rawValue.split(separator: ",").map(String.init)
    }
}

@MainActor
public final class AppSettings: ObservableObject {
    public static let defaultModelId = "gemini-3.5-transcribe-live"

    private enum Keys {
        static let modelId = "settings.model_id"
        static let language = "settings.language_preset"
        static let mode = "settings.transcription_mode"
        static let autoCopyWhenDisconnected = "settings.auto_copy_when_disconnected"
        static let legacyAuthMode = "settings.gemini_auth_mode"
    }

    private let defaults = UserDefaults.standard

    @Published public var modelId: String {
        didSet {
            let clean = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
            defaults.set(clean.isEmpty ? Self.defaultModelId : clean, forKey: Keys.modelId)
        }
    }

    @Published public var languagePreset: LanguagePreset {
        didSet { defaults.set(languagePreset.rawValue, forKey: Keys.language) }
    }

    @Published public var transcriptionMode: TranscriptionMode {
        didSet { defaults.set(transcriptionMode.rawValue, forKey: Keys.mode) }
    }

    @Published public var autoCopyWhenPCDisconnected: Bool {
        didSet { defaults.set(autoCopyWhenPCDisconnected, forKey: Keys.autoCopyWhenDisconnected) }
    }

    @Published public private(set) var hasApiKey: Bool = false

    public var selectedModelChoice: ModelChoice {
        modelId.trimmingCharacters(in: .whitespacesAndNewlines) == Self.defaultModelId
            ? .transcribeDefault
            : .custom
    }

    public init() {
        // Clear deprecated auth-mode preference so older installs never stay on query-string auth.
        defaults.removeObject(forKey: Keys.legacyAuthMode)

        let savedModel = defaults.string(forKey: Keys.modelId)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.modelId = (savedModel?.isEmpty == false) ? savedModel! : Self.defaultModelId

        let savedLang = defaults.string(forKey: Keys.language)
        self.languagePreset = savedLang.flatMap(LanguagePreset.init(rawValue:)) ?? .zhTW

        let savedMode = defaults.string(forKey: Keys.mode)
        self.transcriptionMode = savedMode.flatMap(TranscriptionMode.init(rawValue:)) ?? .smart

        if defaults.object(forKey: Keys.autoCopyWhenDisconnected) == nil {
            self.autoCopyWhenPCDisconnected = true
        } else {
            self.autoCopyWhenPCDisconnected = defaults.bool(forKey: Keys.autoCopyWhenDisconnected)
        }

        self.hasApiKey = (KeychainStore.loadApiKey() != nil)
    }

    public func currentApiKey() -> String? {
        KeychainStore.loadApiKey()
    }

    public func saveApiKey(_ key: String) throws {
        try KeychainStore.saveApiKey(key)
        hasApiKey = (KeychainStore.loadApiKey() != nil)
    }

    public func deleteApiKey() {
        KeychainStore.deleteApiKey()
        hasApiKey = false
    }
}
