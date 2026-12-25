// Copyright 2026 Max97k
// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import UIKit

struct ContentView: View {
    @ObservedObject var ble: BLEPeripheralService
    @ObservedObject var diagnostics: DiagnosticsStore
    @Environment(\.scenePhase) private var scenePhase

    @State private var testText: String = "AKeyboard M1 測試 🚀"

    var body: some View {
        NavigationStack {
            Form {
                Section("連線狀態") {
                    LabeledContent("BLE 狀態", value: ble.lastStatus)
                    LabeledContent("藍牙硬體", value: ble.bluetoothStateText)
                    LabeledContent("Notify 酬載上限", value: ble.isSubscribed ? "\(ble.maxUpdateLength) bytes" : "-")
                    if let err = ble.lastErrorCode {
                        LabeledContent("錯誤碼", value: err)
                            .foregroundStyle(.red)
                    }
                    Button("重新廣播") {
                        ble.restartAdvertising()
                    }
                    .disabled(ble.isSubscribed)
                }

                Section("M1 BLE 傳送測試") {
                    TextField("測試文字", text: $testText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("送出文字至 PC") {
                        ble.send(.text(testText))
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!ble.isSubscribed || ble.isSending || testText.isEmpty)

                    HStack {
                        Button("Backspace") {
                            ble.send(.key(.backspace))
                        }
                        .buttonStyle(.bordered)
                        .disabled(!ble.isSubscribed || ble.isSending)

                        Spacer()

                        Button("Enter") {
                            ble.send(.key(.enter))
                        }
                        .buttonStyle(.bordered)
                        .disabled(!ble.isSubscribed || ble.isSending)
                    }

                    if let failed = ble.lastFailedCommand {
                        Button("重送上一筆（\(failed.summary)）") {
                            ble.resendLastFailed()
                        }
                        .tint(.orange)
                        .disabled(!ble.isSubscribed || ble.isSending)
                    }
                }
            }
            .navigationTitle("AKeyboard M1")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink("診斷") {
                        DiagnosticsView(ble: ble, diagnostics: diagnostics)
                    }
                }
            }
            .onChange(of: ble.shouldKeepScreenAwake) { updateIdleTimer() }
            .onChange(of: scenePhase) { updateIdleTimer() }
            .onAppear { updateIdleTimer() }
        }
    }

    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = (scenePhase == .active) && ble.shouldKeepScreenAwake
    }
}
