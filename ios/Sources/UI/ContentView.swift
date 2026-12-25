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
            VStack(spacing: 16) {
                statusCapsule

                if !settings.hasApiKey {
                    missingKeyBanner
                } else if audio.permissionDenied {
                    micDeniedBanner
                } else if let banner = coordinator.statusBanner {
                    errorBanner(banner)
                }

                transcriptCard

                Spacer(minLength: 8)

                controlsDock
            }
            .padding()
            .navigationTitle("AKeyboard")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("設定")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showDiagnostics = true
                    } label: {
                        Image(systemName: "stethoscope")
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
            .onChange(of: coordinator.shouldKeepScreenAwake) { updateIdleTimer() }
            .onChange(of: scenePhase) {
                audio.refreshPermissionStatus()
                updateIdleTimer()
                if scenePhase != .active {
                    coordinator.abortActiveDictation(reason: "App 進入背景，已停止錄音")
                }
            }
            .onAppear {
                audio.refreshPermissionStatus()
                updateIdleTimer()
            }
            .sensoryFeedback(.impact(weight: .light), trigger: keyHapticCount)
            .sensoryFeedback(.impact(weight: .medium), trigger: coordinator.isHoldingMic)
        }
    }

    private var statusCapsule: some View {
        Button {
            showDiagnostics = true
        } label: {
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(ble.isSubscribed ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(ble.isSubscribed ? "PC 已連線" : "等待 PC")
                        .font(.caption.weight(.medium))
                }

                Divider()
                    .frame(height: 14)

                HStack(spacing: 6) {
                    Circle()
                        .fill(liveDotColor)
                        .frame(width: 8, height: 8)
                    Text("Live: \(live.state.label)")
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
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
        HStack(spacing: 10) {
            Image(systemName: "key.fill")
                .foregroundStyle(.orange)
            Text("尚未設定 Gemini API Key")
                .font(.subheadline)
            Spacer()
            Button("前往設定") {
                showSettings = true
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(12)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }

    private var micDeniedBanner: some View {
        HStack(spacing: 10) {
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
            .controlSize(.small)
        }
        .padding(12)
        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(message)
                .font(.footnote)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
    }

    private var transcriptCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(coordinator.isHoldingMic ? "聆聽中（放開後送出定稿）" : "轉寫預覽")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(ble.lastStatus)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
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
                        Text("按住下方按鈕開始說話。\n暫存字幕僅顯示於手機，定稿後自動經 BLE 輸入至 Windows 游標。")
                            .font(.subheadline)
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 12)
                    }
                }
            }
            .frame(minHeight: 160, maxHeight: .infinity)

            if let failed = ble.lastFailedCommand {
                HStack {
                    if let err = ble.lastErrorCode {
                        Text("錯誤：\(err)")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    Spacer()
                    Button("重送（\(failed.summary)）") {
                        ble.resendLastFailed()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                    .disabled(!ble.isSubscribed || ble.isSending)
                }
            }
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
    }

    private var controlsDock: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                Button {
                    keyHapticCount += 1
                    ble.send(.key(.backspace))
                } label: {
                    Label("Backspace", systemImage: "delete.left")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .disabled(!ble.isSubscribed || ble.isSending)

                Button {
                    keyHapticCount += 1
                    ble.send(.key(.enter))
                } label: {
                    Label("Enter", systemImage: "return")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .disabled(!ble.isSubscribed || ble.isSending)
            }

            if coordinator.isHoldingMic {
                ProgressView(value: Double(audio.micLevel))
                    .tint(.accentColor)
                    .padding(.horizontal, 12)
            }

            VStack(spacing: 6) {
                Image(systemName: coordinator.isHoldingMic ? "waveform" : "mic.fill")
                    .font(.system(size: 32, weight: .semibold))
                    .symbolEffect(.pulse, isActive: coordinator.isHoldingMic)
                Text(micButtonLabel)
                    .font(.headline)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 88)
            .background(micButtonColor, in: RoundedRectangle(cornerRadius: 28))
            .scaleEffect(coordinator.isHoldingMic ? 0.98 : 1.0)
            .animation(.easeInOut(duration: 0.12), value: coordinator.isHoldingMic)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if !coordinator.isHoldingMic {
                            coordinator.beginHoldToSpeak()
                        }
                    }
                    .onEnded { _ in
                        coordinator.endHoldToSpeak()
                    }
            )
            .accessibilityLabel(micButtonLabel)
            .accessibilityAddTraits(.isButton)
        }
    }

    private var micButtonLabel: String {
        if coordinator.isHoldingMic {
            return live.state == .connecting ? "連線 Gemini Live..." : "聆聽中，放開送出"
        }
        return "按住說話"
    }

    private var micButtonColor: Color {
        if !settings.hasApiKey { return .gray }
        if coordinator.isHoldingMic {
            return live.state == .connecting ? .orange : .red
        }
        return .accentColor
    }

    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = (scenePhase == .active) && coordinator.shouldKeepScreenAwake
    }
}
