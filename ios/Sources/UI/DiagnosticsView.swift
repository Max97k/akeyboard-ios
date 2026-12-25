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
    @State private var showTechnicalDetails: Bool = false
    @State private var manualBleText: String = "AKeyboard 測試 🚀"

    private var isLiveBusy: Bool {
        live.state == .connecting || live.state == .streaming
    }

    var body: some View {
        List {
            Section {
                Button {
                    runProbe()
                } label: {
                    HStack {
                        Label(isProbing ? "測試中…" : "測試連線", systemImage: "waveform.badge.magnifyingglass")
                            .font(.body)
                        Spacer()
                        if isProbing {
                            ProgressView()
                        }
                    }
                    .frame(minHeight: 44)
                }
                .disabled(isProbing || !settings.hasApiKey || isLiveBusy)

                if !settings.hasApiKey {
                    Text("請先至設定頁儲存 Gemini API Key。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if isLiveBusy {
                    Text("錄音或連線進行中，請結束後再測試。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if let result = live.lastProbeResult {
                    Text(result)
                        .font(.footnote)
                        .textSelection(.enabled)
                }
            } header: {
                Text("Google 語音連線測試")
            } footer: {
                Text("確認 API Key 有效且可連上 Google 伺服器（不需連接電腦）。")
            }

            Section("Windows 電腦藍牙連線") {
                LabeledContent("連線狀態", value: ble.isSubscribed ? "已連線" : "等待連線")
                    .font(.subheadline)
                LabeledContent("詳細狀態", value: ble.lastStatus)
                    .font(.footnote)

                TextField("測試文字", text: $manualBleText)
                    .font(.body)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        sendTestButton
                        Spacer()
                        reopenConnectionButton
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        sendTestButton
                        reopenConnectionButton
                    }
                }
            }

            Section {
                DisclosureGroup("進階技術資訊", isExpanded: $showTechnicalDetails) {
                    LabeledContent("CBManagerState", value: ble.bluetoothStateText)
                    LabeledContent("開放連線中", value: ble.isAdvertising ? "是" : "否")
                    LabeledContent("maxUpdateValueLength", value: "\(ble.maxUpdateLength) bytes")
                    LabeledContent("BLE 錯誤碼", value: ble.lastErrorCode ?? "無")
                    LabeledContent("WebSocket 狀態", value: live.state.label)
                    LabeledContent("Model ID", value: settings.modelId)
                    LabeledContent("Setup 延遲", value: live.lastSetupLatencyMs.map { "\($0) ms" } ?? "-")
                    LabeledContent("Last Close Code", value: live.lastCloseCode.map(String.init) ?? "-")
                    LabeledContent("硬體取樣率", value: audio.hardwareSampleRate > 0 ? "\(Int(audio.hardwareSampleRate)) Hz" : "-")
                    LabeledContent("已送出 PCM 區塊", value: "\(audio.chunksEmitted)")
                    LabeledContent("麥克風音量") {
                        ProgressView(value: Double(audio.micLevel))
                            .frame(width: 110)
                            .accessibilityHidden(true)
                    }
                }
                .font(.footnote)
            }

            Section("環形日誌（\(diagnostics.entries.count) / \(DiagnosticsStore.maxEntries)）") {
                if diagnostics.entries.isEmpty {
                    Text("尚無日誌")
                        .font(.footnote)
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
        .navigationTitle("診斷")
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

    private var sendTestButton: some View {
        Button("傳送測試文字") {
            ble.send(.text(manualBleText))
        }
        .buttonStyle(.borderedProminent)
        .frame(minHeight: 44)
        .disabled(!ble.isSubscribed || ble.isSending || manualBleText.isEmpty)
    }

    private var reopenConnectionButton: some View {
        Button("重新開放電腦連線") {
            ble.restartAdvertising()
        }
        .buttonStyle(.bordered)
        .frame(minHeight: 44)
        .disabled(ble.isSubscribed)
    }

    private func runProbe() {
        guard let key = settings.currentApiKey() else { return }
        isProbing = true
        Task { @MainActor in
            _ = await live.runHandshakeProbe(
                apiKey: key,
                modelId: settings.modelId,
                languageCodes: settings.languagePreset.codes,
                mode: settings.transcriptionMode
            )
            isProbing = false
        }
    }
}
