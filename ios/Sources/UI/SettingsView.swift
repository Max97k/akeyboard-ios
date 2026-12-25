// Copyright 2026 Max97k
// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import UIKit

struct SettingsView: View {
    private static let aiStudioURL = URL(string: "https://aistudio.google.com/apikey")!
    private static let windowsScriptURL = URL(string: "https://github.com/Max97k/akeyboard-ios/blob/main/bridge/akeyboard_ble_bridge.py")!
    private static let repoURL = URL(string: "https://github.com/Max97k/akeyboard-ios")!
    private static let windowsRunCommand = "pip install bleak==3.1.0\npython akeyboard_ble_bridge.py"

    @ObservedObject var settings: AppSettings
    @ObservedObject var live: GeminiLiveClient

    @State private var apiKeyInput: String = ""
    @State private var isVerifying: Bool = false
    @State private var verifyMessage: String?
    @State private var verifyIsError: Bool = false
    @State private var modelChoice: ModelChoice = .transcribeDefault
    @State private var copiedCommand: Bool = false

    var body: some View {
        Form {
            Section {
                Link(destination: Self.aiStudioURL) {
                    Label("前往 Google AI Studio 取得金鑰", systemImage: "arrow.up.right.square")
                        .font(.body)
                }

                SecureField("貼上 Gemini API Key", text: $apiKeyInput)
                    .font(.body)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        pasteButton
                        Spacer()
                        verifyAndSaveButton
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        pasteButton
                        verifyAndSaveButton
                    }
                }

                LabeledContent("目前狀態", value: settings.hasApiKey ? "已儲存於 Keychain" : "未設定")
                    .font(.subheadline)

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
                Text("驗證通過後才會儲存於本機 Keychain（ThisDeviceOnly），不會同步至 iCloud 或寫入日誌。")
            }

            Section("轉寫設定") {
                Picker("模型", selection: $modelChoice) {
                    ForEach(ModelChoice.allCases) { choice in
                        Text(choice.displayName).tag(choice)
                    }
                }
                .onChange(of: modelChoice) {
                    if modelChoice == .transcribeDefault {
                        settings.modelId = AppSettings.defaultModelId
                    }
                }

                if modelChoice == .custom {
                    TextField("自訂模型 ID（選填）", text: $settings.modelId)
                        .font(.body)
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

                Toggle("未連電腦時自動複製到剪貼簿", isOn: $settings.autoCopyWhenPCDisconnected)
            }

            Section {
                Link(destination: Self.windowsScriptURL) {
                    Label("下載 Windows 程式（GitHub）", systemImage: "arrow.up.right.square")
                        .font(.body)
                }

                Text(Self.windowsRunCommand)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(.vertical, 4)

                Button {
                    UIPasteboard.general.string = Self.windowsRunCommand
                    copiedCommand = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(2))
                        copiedCommand = false
                    }
                } label: {
                    Label(copiedCommand ? "已複製" : "複製指令", systemImage: copiedCommand ? "checkmark" : "doc.on.doc")
                }
            } header: {
                Text("Windows 電腦程式")
            } footer: {
                Text("需要 Windows 10/11 與 Python 3.10+。使用前請先在 Windows 藍牙設定完成一次配對，並請先將 Windows 輸入法切換為英文（ENG）。")
            }

            Section("關於 AKeyboard") {
                LabeledContent("版本", value: appVersionText)
                    .font(.subheadline)
                Link(destination: Self.repoURL) {
                    Label("查看 GitHub 原始碼", systemImage: "arrow.up.right.square")
                        .font(.body)
                }
            }
        }
        .navigationTitle("設定")
        .onAppear {
            modelChoice = settings.selectedModelChoice
        }
    }

    private var pasteButton: some View {
        Button("貼上") {
            if let clip = UIPasteboard.general.string {
                apiKeyInput = clip.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        .buttonStyle(.bordered)
        .frame(minHeight: 44)
    }

    private var verifyAndSaveButton: some View {
        Button(isVerifying ? "驗證中…" : "驗證並儲存") {
            verifyAndSave()
        }
        .buttonStyle(.borderedProminent)
        .frame(minHeight: 44)
        .disabled(isVerifying || apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private var appVersionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        return "v\(version) (Build \(build))"
    }

    private func verifyAndSave() {
        let trimmed = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isVerifying = true
        verifyMessage = nil

        Task { @MainActor in
            let result = await live.validateApiKey(trimmed)
            isVerifying = false
            switch result {
            case .success(let count):
                do {
                    try settings.saveApiKey(trimmed)
                    verifyMessage = "驗證成功並已儲存（可用模型數：\(count)）"
                    verifyIsError = false
                    apiKeyInput = ""
                } catch {
                    verifyMessage = error.localizedDescription
                    verifyIsError = true
                }
            case .failure(let err):
                verifyMessage = "\(err.code)：\(err.userMessage)"
                verifyIsError = true
            }
        }
    }
}
