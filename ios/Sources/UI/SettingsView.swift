// Copyright 2026 Max97k
// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import UIKit

struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var live: GeminiLiveClient

    @State private var apiKeyInput: String = ""
    @State private var isVerifying: Bool = false
    @State private var verifyMessage: String?
    @State private var verifyIsError: Bool = false

    var body: some View {
        Form {
            Section {
                SecureField("貼上 Gemini API Key", text: $apiKeyInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                HStack {
                    Button("從剪貼簿貼上") {
                        if let clip = UIPasteboard.general.string {
                            apiKeyInput = clip.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Button(isVerifying ? "驗證中..." : "儲存並驗證") {
                        saveAndVerify()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isVerifying || apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                LabeledContent("目前狀態", value: settings.hasApiKey ? "已儲存於 Keychain" : "未設定")
                if let verifyMessage {
                    Text(verifyMessage)
                        .font(.footnote)
                        .foregroundStyle(verifyIsError ? .red : .green)
                }

                if settings.hasApiKey {
                    Button("清除已儲存的 API Key", role: .destructive) {
                        settings.deleteApiKey()
                        apiKeyInput = ""
                        verifyMessage = "已清除 API Key"
                        verifyIsError = false
                    }
                }
            } header: {
                Text("Google AI Studio API Key")
            } footer: {
                Text("金鑰加密儲存於本機 Keychain（ThisDeviceOnly），不會同步至 iCloud 或寫入日誌。")
            }

            Section("轉寫參數") {
                LabeledContent("Model ID") {
                    TextField("gemini-3.5-transcribe-live", text: $settings.modelId)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Picker("語言", selection: $settings.languagePreset) {
                    ForEach(LanguagePreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }

                Picker("模式", selection: $settings.transcriptionMode) {
                    ForEach(TranscriptionMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
            }

            Section {
                Picker("認證方式", selection: $settings.authMode) {
                    ForEach(GeminiAuthMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
            } header: {
                Text("進階 / 除錯")
            } footer: {
                Text("若 WebSocket 握手被拒，可免重新編譯直接切換 Header 或 Query String 測試。")
            }
        }
        .navigationTitle("設定")
    }

    private func saveAndVerify() {
        let trimmed = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try settings.saveApiKey(trimmed)
        } catch {
            verifyMessage = error.localizedDescription
            verifyIsError = true
            return
        }

        isVerifying = true
        verifyMessage = nil
        Task { @MainActor in
            let result = await live.validateApiKey(trimmed)
            isVerifying = false
            switch result {
            case .success(let count):
                verifyMessage = "驗證成功（可用模型數：\(count)）"
                verifyIsError = false
                apiKeyInput = ""
            case .failure(let err):
                verifyMessage = "\(err.code)：\(err.userMessage)"
                verifyIsError = true
            }
        }
    }
}
