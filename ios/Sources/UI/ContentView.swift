// Copyright 2026 Max97k
// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import UIKit

struct ContentView: View {
    @ObservedObject var coordinator: DictationCoordinator
    @ObservedObject var settings: AppSettings
    @ObservedObject var ble: BLEPeripheralService
    @ObservedObject var audio: AudioCaptureManager
    @ObservedObject var live: GeminiLiveClient
    @ObservedObject var diagnostics: DiagnosticsStore
    @Environment(\.scenePhase) private var scenePhase

    @State private var showSettings = false
    @State private var showDiagnostics = false
    @State private var keyHapticCount = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                statusCard

                if !settings.hasApiKey {
                    missingKeyBanner
                } else if audio.permissionDenied {
                    micDeniedBanner
                } else if let banner = coordinator.statusBanner {
                    errorBanner(banner)
                } else if let info = coordinator.infoBanner {
                    infoBanner(info)
                }

                transcriptCard

                if !coordinator.recentHistory.isEmpty {
                    recentHistoryCard
                }

                controlsDock
            }
            .padding(16)
            .navigationTitle("AKeyboard")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("設定")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showDiagnostics = true
                    } label: {
                        Image(systemName: "stethoscope")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("診斷")
                }
            }
            .navigationDestination(isPresented: $showSettings) {
                SettingsView(settings: settings, live: live)
            }
            .navigationDestination(isPresented: $showDiagnostics) {
                DiagnosticsView(
                    settings: settings,
                    ble: ble,
                    audio: audio,
                    live: live,
                    diagnostics: diagnostics
                )
            }
            .onReceive(NotificationCenter.default.publisher(for: .akeyboardStartHandsFree)) { _ in
                coordinator.consumePendingHandsFreeTrigger()
            }
            .onChange(of: coordinator.shouldKeepScreenAwake) { updateIdleTimer() }
            .onChange(of: ble.isSubscribed) {
                if ble.isSubscribed {
                    coordinator.warmUpIfReady()
                }
            }
            .onChange(of: scenePhase) {
                audio.refreshPermissionStatus()
                updateIdleTimer()
                if scenePhase == .active {
                    coordinator.warmUpIfReady()
                    coordinator.consumePendingHandsFreeTrigger()
                } else {
                    coordinator.abortActiveDictation(reason: "App 進入背景，已停止錄音")
                }
            }
            .onAppear {
                audio.refreshPermissionStatus()
                updateIdleTimer()
                coordinator.warmUpIfReady()
                coordinator.consumePendingHandsFreeTrigger()
            }
            .sensoryFeedback(.impact(weight: .light), trigger: keyHapticCount)
            .sensoryFeedback(.impact(weight: .medium), trigger: coordinator.isListeningActive)
            .sensoryFeedback(.success, trigger: coordinator.completionHapticCount)
        }
    }

    private var statusCard: some View {
        Button {
            showDiagnostics = true
        } label: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    pcStatusItem
                    Divider()
                        .frame(height: 28)
                    googleStatusItem
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 8) {
                    pcStatusItem
                    Divider()
                    googleStatusItem
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("點擊開啟診斷資訊")
    }

    private var pcStatusItem: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(ble.isSubscribed ? Color.green : Color.orange)
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text("Windows 電腦")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text(ble.isSubscribed ? "已連線" : "等待連線")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
            }
            Spacer(minLength: 4)
        }
    }

    private var googleStatusItem: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(liveDotColor)
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text("Google 語音")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text(live.state.label)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
        }
    }

    private var liveDotColor: Color {
        switch live.state {
        case .idle: .secondary
        case .connecting: .orange
        case .streaming: .green
        case .error: .red
        }
    }

    private var missingKeyBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "key.fill")
                .foregroundStyle(.orange)
            Text("尚未設定 Google API Key")
                .font(.subheadline)
            Spacer()
            Button("前往設定") {
                showSettings = true
            }
            .buttonStyle(.borderedProminent)
            .frame(minHeight: 44)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
    }

    private var micDeniedBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "mic.slash.fill")
                .foregroundStyle(.red)
            Text("麥克風權限已關閉")
                .font(.subheadline)
            Spacer()
            Button("開啟設定") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .buttonStyle(.borderedProminent)
            .frame(minHeight: 44)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(message)
                .font(.footnote)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 16))
    }

    private func infoBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text(message)
                .font(.footnote)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
    }

    private var transcriptCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(headerTitle)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(ble.lastStatus)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !coordinator.interimText.isEmpty {
                        Text(coordinator.interimText)
                            .font(.body)
                            .italic()
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if !coordinator.finalText.isEmpty {
                        Text(coordinator.finalText)
                            .font(.title3.weight(.medium))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if coordinator.interimText.isEmpty && coordinator.finalText.isEmpty {
                        Text("點一下「開始錄音」，說完再點「停止並送出」。\n也可綁定側邊動作按鈕啟動免觸碰輸入。")
                            .font(.subheadline)
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 8)
                    }
                }
            }
            .frame(minHeight: 110, maxHeight: .infinity)

            if let failed = ble.lastFailedCommand {
                HStack(spacing: 8) {
                    if let err = ble.lastErrorCode {
                        Text("錯誤：\(err)")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    Spacer()
                    Button("重送（\(failed.summary)）") {
                        ble.resendLastFailed()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .frame(minHeight: 44)
                    .disabled(!ble.isSubscribed || ble.isSending)
                }
            }
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var headerTitle: String {
        if coordinator.isHandsFreeActive {
            return "免觸碰聆聽中"
        }
        if coordinator.isManualListening {
            return live.state == .connecting ? "連線中" : "錄音中"
        }
        return "轉寫預覽"
    }

    private var recentHistoryCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("最近 3 筆（記憶體）")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.bottom, 2)

            ForEach(coordinator.recentHistory) { item in
                HStack(spacing: 4) {
                    Text(item.text)
                        .font(.subheadline)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Button {
                        UIPasteboard.general.string = item.text
                        keyHapticCount += 1
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.body)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("複製")

                    Button {
                        coordinator.resendHistoryItem(item)
                        keyHapticCount += 1
                    } label: {
                        Image(systemName: "paperplane")
                            .font(.body)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .disabled(!ble.isSubscribed || ble.isSending)
                    .accessibilityLabel("重送")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var controlsDock: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Button {
                    keyHapticCount += 1
                    ble.send(.key(.backspace))
                } label: {
                    Label("刪除", systemImage: "delete.left")
                        .font(.body.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .disabled(!ble.isSubscribed || ble.isSending)
                .accessibilityLabel("刪除")

                Button {
                    keyHapticCount += 1
                    ble.send(.key(.enter))
                } label: {
                    Label("換行", systemImage: "return")
                        .font(.body.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .disabled(!ble.isSubscribed || ble.isSending)
                .accessibilityLabel("換行")
            }

            if coordinator.isListeningActive {
                ProgressView(value: Double(audio.micLevel))
                    .tint(micButtonColor)
                    .padding(.horizontal, 8)
                    .accessibilityHidden(true)
            }

            Button {
                coordinator.toggleManualDictation()
            } label: {
                VStack(spacing: 6) {
                    Image(systemName: micSymbolName)
                        .font(.system(size: 28, weight: .semibold))
                        .symbolEffect(.pulse, isActive: coordinator.isListeningActive)
                    Text(micButtonLabel)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 76)
                .padding(.vertical, 10)
                .background(micButtonColor, in: RoundedRectangle(cornerRadius: 20))
            }
            .buttonStyle(.plain)
            .disabled(!settings.hasApiKey && !coordinator.isListeningActive)
            .accessibilityLabel(micButtonLabel)
        }
    }

    private var micSymbolName: String {
        if coordinator.isListeningActive {
            return live.state == .connecting ? "ellipsis.circle" : "stop.circle.fill"
        }
        return "mic.fill"
    }

    private var micButtonLabel: String {
        if coordinator.isHandsFreeActive {
            return live.state == .connecting ? "連線中…（點擊取消）" : "免觸碰聆聽中（點擊結束）"
        }
        if coordinator.isManualListening {
            if live.state == .connecting {
                return "連線中…（點擊取消）"
            }
            let mins = coordinator.elapsedSeconds / 60
            let secs = coordinator.elapsedSeconds % 60
            return String(format: "停止並送出 %02d:%02d", mins, secs)
        }
        return "開始錄音"
    }

    private var micButtonColor: Color {
        if !settings.hasApiKey { return .gray }
        if coordinator.isListeningActive {
            return live.state == .connecting ? .orange : .red
        }
        return .accentColor
    }

    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = (scenePhase == .active) && coordinator.shouldKeepScreenAwake
    }
}
