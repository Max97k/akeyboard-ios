// Copyright 2026 Max97k
// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import UIKit

struct DiagnosticsView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var ble: BLEPeripheralService
    @ObservedObject var audio: AudioCaptureManager
    @ObservedObject var live: GeminiLiveClient
    @ObservedObject var diagnostics: DiagnosticsStore

    @State private var isProbing: Bool = false
    @State private var manualBleText: String = "AKeyboard M1 測試 🚀"

    var body: some View {
        List {
            Section("API + Live 握手探測") {
                Button {
                    runProbe()
                } label: {
                    HStack {
                        Image(systemName: "waveform.badge.magnifyingglass")
                        Text(isProbing ? "探測中..." : "執行 API + Live 握手探測")
                        Spacer()
                        if isProbing {
                            ProgressView()
                        }
                    }
                }
                .disabled(isProbing || !settings.hasApiKey)

                if !settings.hasApiKey {
                    Text("請先至設定頁儲存 Gemini API Key。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let result = live.lastProbeResult {
                    Text(result)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                }
            }

            Section("BLE 狀態") {
                LabeledContent("CBManagerState", value: ble.bluetoothStateText)
                LabeledContent("廣播中", value: ble.isAdvertising ? "是" : "否")
                LabeledContent("PC 已訂閱", value: ble.isSubscribed ? "是" : "否")
                LabeledContent("maxUpdateValueLength", value: "\(ble.maxUpdateLength) bytes")
                LabeledContent("最後錯誤碼", value: ble.lastErrorCode ?? "無")
            }

            Section("Gemini Live & 音訊") {
                LabeledContent("WebSocket 狀態", value: live.state.label)
                LabeledContent("認證方式", value: settings.authMode.rawValue)
                LabeledContent("Model ID", value: settings.modelId)
                LabeledContent("Setup 延遲", value: live.lastSetupLatencyMs.map { "\($0) ms" } ?? "-")
                LabeledContent("Last Close Code", value: live.lastCloseCode.map(String.init) ?? "-")
                LabeledContent("硬體取樣率", value: audio.hardwareSampleRate > 0 ? "\(Int(audio.hardwareSampleRate)) Hz" : "-")
                LabeledContent("已送出 PCM 區塊", value: "\(audio.chunksEmitted)")
                LabeledContent("麥克風音量") {
                    ProgressView(value: Double(audio.micLevel))
                        .frame(width: 110)
                }
            }

            Section("手動 BLE 測試（隔離排錯）") {
                TextField("測試文字", text: $manualBleText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                HStack {
                    Button("送出測試文字") {
                        ble.send(.text(manualBleText))
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!ble.isSubscribed || ble.isSending || manualBleText.isEmpty)

                    Spacer()

                    Button("重新廣播") {
                        ble.restartAdvertising()
                    }
                    .buttonStyle(.bordered)
                    .disabled(ble.isSubscribed)
                }
            }

            Section("環形日誌（\(diagnostics.entries.count) / \(DiagnosticsStore.maxEntries)）") {
                if diagnostics.entries.isEmpty {
                    Text("尚無日誌")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(diagnostics.entries.reversed()) { entry in
                        Text(entry.formatted)
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .navigationTitle("診斷日誌")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("複製") {
                    UIPasteboard.general.string = diagnostics.exportText()
                }
                Button("清除", role: .destructive) {
                    diagnostics.clear()
                }
            }
        }
    }

    private func runProbe() {
        guard let key = settings.currentApiKey() else { return }
        isProbing = true
        Task { @MainActor in
            _ = await live.runHandshakeProbe(
                apiKey: key,
                modelId: settings.modelId,
                languageCodes: settings.languagePreset.codes,
                mode: settings.transcriptionMode,
                authMode: settings.authMode
            )
            isProbing = false
        }
    }
}
