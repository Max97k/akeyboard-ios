// Copyright 2026 Max97k
// SPDX-License-Identifier: Apache-2.0

import SwiftUI

struct DiagnosticsView: View {
    @ObservedObject var ble: BLEPeripheralService
    @ObservedObject var diagnostics: DiagnosticsStore

    var body: some View {
        List {
            Section("BLE 狀態") {
                LabeledContent("CBManagerState", value: ble.bluetoothStateText)
                LabeledContent("廣播中", value: ble.isAdvertising ? "是" : "否")
                LabeledContent("PC 已訂閱", value: ble.isSubscribed ? "是" : "否")
                LabeledContent("maxUpdateValueLength", value: "\(ble.maxUpdateLength) bytes")
                LabeledContent("最後錯誤碼", value: ble.lastErrorCode ?? "無")
            }

            Section("環形日誌（\(diagnostics.entries.count) / \(DiagnosticsStore.maxEntries)）") {
                if diagnostics.entries.isEmpty {
                    Text("尚無日誌")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(diagnostics.entries.reversed()) { entry in
                        Text(entry.formatted)
                            .font(.system(.caption, design: .monospaced))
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
}
